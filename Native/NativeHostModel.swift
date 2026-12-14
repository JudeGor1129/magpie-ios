import AVFoundation
import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

struct NativeCoreStartFailure: Error {
  var message: String
}

struct NativeLocalGatewayInfo: Decodable, Equatable {
  var enabled: Bool = false
  var host: String = ""
  var port: Int = 3425
  var localURL: String = ""
  var lanURL: String = ""
  var keyReady: Bool = false
  var apiKey: String = ""
  var caFingerprint: String = ""
  var caCertificate: String = ""
  var error: String = ""
  var addresses: [String] = []

  init() {}

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
    port = try values.decodeIfPresent(Int.self, forKey: .port) ?? 3425
    localURL = try values.decodeIfPresent(String.self, forKey: .localURL) ?? ""
    lanURL = try values.decodeIfPresent(String.self, forKey: .lanURL) ?? ""
    keyReady = try values.decodeIfPresent(Bool.self, forKey: .keyReady) ?? false
    apiKey = try values.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
    caFingerprint = try values.decodeIfPresent(String.self, forKey: .caFingerprint) ?? ""
    caCertificate = try values.decodeIfPresent(String.self, forKey: .caCertificate) ?? ""
    error = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
    addresses = try values.decodeIfPresent([String].self, forKey: .addresses) ?? []
  }

  private enum CodingKeys: String, CodingKey {
    case enabled
    case host, port, localURL, lanURL, keyReady
    case apiKey
    case caFingerprint
    case caCertificate
    case error
    case addresses
  }
}

struct NativePluginImportOutcome {
  var name: String
  var spec: String
  var enabled: Bool
}

struct NativePluginImportFailure: Error {
  var message: String
}

struct NativePageSnapshot {
  var url: URL?
  var isRemote: Bool
  var dataStoreIdentifier: UUID?
  var message: String
  var pendingView: String?
}

@MainActor
final class NativeHostModel: ObservableObject {
  enum LocalState: Equatable {
    case stopped
    case starting
    case running
    case stopping
    case failed(String)

    var title: String {
      switch self {
      case .stopped:
        return "本地服务已停止"
      case .starting:
        return "正在启动本地服务"
      case .running:
        return "本地服务运行中"
      case .stopping:
        return "正在停止本地服务"
      case .failed(let message):
        return message
      }
    }
  }

  enum AppActivity: Equatable {
    case foreground
    case background
  }

  @Published private(set) var localState: LocalState = .stopped {
    didSet {
      syncSupport()
      if localState == .running { processSharedInbox() }
    }
  }
  @Published private(set) var localURL: URL?
  @Published private(set) var pageURL: URL?
  @Published private(set) var pageTheme: NativePageTheme = .system

  func applyPageTheme(_ theme: NativePageTheme) {
    guard pageTheme != theme else { return }
    pageTheme = theme
  }

  var activeConnection: NativeConnection? {
    guard pageIsRemote, let id: UUID = pageDataStoreIdentifier else { return nil }
    return remoteConnections.first { $0.id == id }
  }

  var instanceLabel: String {
    pageIsRemote ? activeConnection?.name ?? "远程" : "本机"
  }
  @Published private(set) var pageIsRemote = false
  @Published private(set) var pageDataStoreIdentifier: UUID? {
    didSet {
      if oldValue != pageDataStoreIdentifier { applyPageTheme(.system) }
    }
  }
  @Published private(set) var pageProgress: Double = 0
  @Published private(set) var pageMessage = "正在启动本地 Magpie 服务。"
  @Published private(set) var pageIsLoading = false
  @Published private(set) var pageReloadRevision = 0
  @Published private(set) var shareFileURL: URL?
  @Published private(set) var appActivity: AppActivity = .foreground
  @Published private(set) var remoteConnections: [NativeConnection]
  @Published private(set) var remoteStatuses: [UUID: NativeConnectionStatus] = [:]
  @Published private(set) var pendingImport: NativeImportPreview?
  @Published private(set) var pendingRemoteLink: NativeRemoteSignInPreview?
  @Published private(set) var pendingExternalURL: URL?
  @Published private(set) var selectedDocumentURL: URL?
  @Published private(set) var notice: String?
  @Published private(set) var isUITest: Bool
  @Published private(set) var isImportingLocalPlugin = false
  @Published private(set) var localGatewayInfo = NativeLocalGatewayInfo()
  @Published private(set) var revealedLocalGatewayAPIKey: String?
  @Published private(set) var isConfiguringLocalGateway = false
  @Published var backgroundGraceEnabled: Bool {
    didSet {
      UserDefaults.standard.set(backgroundGraceEnabled, forKey: "backgroundGraceEnabled")
      syncSupport()
      if backgroundGraceEnabled {
        beginBackgroundGraceIfNeeded(for: .localWork)
      } else {
        endBackgroundGrace()
      }
    }
  }
  @Published var keepScreenAwakeForLocalService: Bool {
    didSet {
      UserDefaults.standard.set(keepScreenAwakeForLocalService, forKey: "keepScreenAwakeForLocalService")
      applyIdleTimerPolicy()
    }
  }

  private let systemLogin: NativeSystemLogin = NativeSystemLogin()
  let webShare = NativeWebShareModel()
  let gatewayContinuation: NativeGatewayContinuation = NativeGatewayContinuation()
  let backgroundSupport: NativeBackgroundSupport = NativeBackgroundSupport()
  private var graceWatch: Task<Void, Never>?
  private var gatewayEvents: AnyCancellable?
  private static let workNotification: Notification.Name = Notification.Name("MagpieLocalWorkChanged")

  private func observeGateway() {
    gatewayEvents = NotificationCenter.default.publisher(for: Self.workNotification).sink { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.localState == .running else { return }
        self.gatewayContinuation.refreshPending()
        self.syncSupport()
        if self.appActivity == .background { self.beginBackgroundGraceIfNeeded(for: .localWork) }
        self.endBackgroundGraceIfLocalWorkIsComplete()
      }
    }
    MagpieObserveGatewayWork {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: NativeHostModel.workNotification, object: nil)
      }
    }
  }

  private func syncSupport() {
    let enabled: Bool = !isUITest && backgroundGraceEnabled && localState == .running
    backgroundSupport.setEnabled(enabled)
    gatewayContinuation.configure(enabled: enabled, foreground: sceneIsActive && appActivity == .foreground)
    backgroundSupport.setWorkActive(enabled && MagpieGatewayPending() > 0 && !gatewayContinuation.accepted)
  }
  private var keyRequest: Int = 0
  private let credentialVault = NativeCredentialVault()
  private let repository: NativeConnectionRepository
  private let storageRoot: URL
  private let worker = DispatchQueue(label: "ai.usemagpie.ios.local-core", qos: .userInitiated)
  private var startGeneration = 0
  private var coreStartAttempted = false
  private var selectedDocumentHasAccess = false
  @Published private(set) var pendingIncomingPlugin: NativeIncomingPlugin?
  @Published var pluginScreenIsVisible = false
  var pluginFilePickerIsVisible = false
  private var incomingURLs: [URL] = []
  private var incomingItem: NativeIncomingItem?
  private var shareInboxInFlight = false
  private var processedShareInboxPaths: Set<String> = []
  private var pendingSharedInboxFile: URL?
  @Published private(set) var incomingSheetActive = false
  private var pendingWebView: String?
  private var localWebSessionReady = false
  private var sceneIsActive = false
  private var backgroundTaskIdentifier: UIBackgroundTaskIdentifier = .invalid
  private var backgroundExecution = NativeBackgroundExecutionWindow()
  private var backgroundExecutionPurpose: NativeBackgroundExecutionPurpose?
  private var backgroundAttemptedThisActivation = false

  init() {
    let environment: [String: String] = ProcessInfo.processInfo.environment
    let testing: Bool = environment["MAGPIE_UI_TEST"] != nil
    isUITest = testing
    NativeBackgroundSupport.migrateDefaults(.standard)
    backgroundGraceEnabled = !testing && (UserDefaults.standard.object(forKey: "backgroundGraceEnabled") as? Bool ?? true)
    keepScreenAwakeForLocalService = !testing && (UserDefaults.standard.object(forKey: "keepScreenAwakeForLocalService") as? Bool ?? true)
    let fileManager: FileManager = FileManager.default
    let baseURL: URL
    if testing {
      baseURL = fileManager.temporaryDirectory
        .appendingPathComponent("MagpieUITest-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    } else {
      let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? fileManager.temporaryDirectory
      baseURL = applicationSupport.appendingPathComponent("Magpie", isDirectory: true)
    }
    storageRoot = baseURL
    let connectionRepository: NativeConnectionRepository = NativeConnectionRepository(rootURL: baseURL)
    repository = connectionRepository
    remoteConnections = testing ? [] : connectionRepository.load()
    gatewayContinuation.onAcceptanceChange = { [weak self] _ in
      self?.syncSupport()
      self?.endBackgroundGraceIfLocalWorkIsComplete()
    }
    if !testing { observeGateway() }
    webShare.onConfigurationFinished = { [weak self] in
      self?.endBackgroundGraceIfLocalWorkIsComplete()
    }
  }

  var foregroundNotice: String? {
    guard localState == .running else { return nil }
    return backgroundGraceEnabled
      ? "后台按实际请求处理。系统锁屏任务需手动开启，iOS 仍可能暂停服务。"
      : "后台保活已关闭；本机服务仅保证前台运行。"
  }

  var currentPageStatus: String {
    pageIsRemote ? "远程 Magpie Web 管理界面" : localState.title
  }

  func startLocalIfNeeded() {
    guard localState == .stopped, !coreStartAttempted else { return }
    startLocal()
  }

  func startLocal() {
    guard localState == .stopped, !coreStartAttempted else {
      notice = "本地核心每个 App 进程只能启动一次。请退出并重新打开 Magpie 后再试。"
      return
    }
    coreStartAttempted = true
    startGeneration += 1
    let generation = startGeneration
    let rootPath = storageRoot.path
    localState = .starting
    pageIsRemote = false
    pageDataStoreIdentifier = nil
    pageURL = nil
    pageMessage = "正在启动本地 Magpie 服务。"
    pageIsLoading = true
    worker.async { [weak self] in
      let result = Self.startCore(rootPath: rootPath)
      Task { @MainActor [weak self] in
        guard let self else { return }
        guard generation == self.startGeneration else {
          if case .success = result {
            self.worker.async {
              MagpieStop()
            }
          }
          return
        }
        switch result {
        case .success(let url):
          self.localURL = url
          self.pageURL = url
          self.localState = .running
          self.refreshLocalGatewayInfo()
          self.pageMessage = "正在加载本地 Magpie 页面。"
          self.applyIdleTimerPolicy()
          if self.appActivity == .background {
            self.beginBackgroundGraceIfNeeded(for: .localWork)
          }
        case .failure(let failure):
          self.localState = .failed(failure.message)
          self.pageMessage = failure.message
          self.pageIsLoading = false
        }
      }
    }
  }

  func stopLocal() {
    guard localState == .running || localState == .starting || isFailure else { return }
    startGeneration += 1
    endBackgroundGrace()
    webShare.reset()
    hideLocalGatewayAPIKey()
    localGatewayInfo = NativeLocalGatewayInfo()
    systemLogin.cancel()
    let keepRemotePage = pageIsRemote
    localState = .stopping
    applyIdleTimerPolicy()
    if !keepRemotePage {
      pageURL = nil
      pageIsLoading = false
    }
    localURL = nil
    worker.async { [weak self] in
      MagpieStop()
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.localState = .stopped
        if !keepRemotePage {
          self.pageMessage = "本地服务已停止。请退出并重新打开 App 后再启动核心。"
        }
      }
    }
  }

  func updateActivity(_ phase: ScenePhase) {
    switch phase {
    case .active:
      sceneIsActive = true
      appActivity = .foreground
      syncSupport()
      endBackgroundGrace()
      backgroundAttemptedThisActivation = false
      if recoveryRevision == pageReloadRevision { reloadPage() }
      recoveryRevision = nil
      webShare.refreshIfEnabled()
      refreshLocalGatewayInfo()
      if case .restoreMissingLocalPage = NativeLifecyclePolicy.foregroundPageAction(
        currentPageExists: pageURL != nil,
        localPageCanBeRestored: localState == .running && localURL != nil
      ), let localURL {
        pageURL = localURL
      }
      applyIdleTimerPolicy()
      processSharedInbox()
    case .background:
      sceneIsActive = false
      appActivity = .background
      syncSupport()
      webShare.hideKey()
      hideLocalGatewayAPIKey()
      applyIdleTimerPolicy()
      beginBackgroundGraceIfNeeded(for: .localWork)
    case .inactive:
      sceneIsActive = false
      webShare.hideKey()
      hideLocalGatewayAPIKey()
      syncSupport()
      applyIdleTimerPolicy()
    @unknown default:
      break
    }
  }

  func openInSystemBrowser(_ url: URL, fromLocalPage: Bool) {
    if fromLocalPage {
      prepareSystemBrowserHandoff(fromLocalPage: true)
    }
    UIApplication.shared.open(url, options: [:]) { [weak self] opened in
      guard !opened, let self else { return }
      self.finishSystemBrowserHandoff()
      self.notice = "系统无法打开该链接。"
    }
  }

  private var hasPendingLocalWork: Bool {
    NativeLifecyclePolicy.hasPendingLocalWork(
      localServiceIsRunning: localState == .running,
      pageIsLocal: !pageIsRemote,
      pageIsLoading: pageIsLoading,
      configurationWriteActive: isConfiguringLocalGateway || webShare.isConfiguring,
      pluginImportActive: isImportingLocalPlugin,
      sharedWebRequestActive: MagpieWebShareBusy() != 0,
      gatewayRequestActive: MagpieGatewayPending() > 0 && !gatewayContinuation.accepted
    )
  }

  private func beginBackgroundGraceIfNeeded(
    for purpose: NativeBackgroundExecutionPurpose,
    allowForegroundHandoff: Bool = false
  ) {
    let isHandoff = purpose == .systemBrowserHandoff && allowForegroundHandoff && sceneIsActive
    let canBegin = NativeLifecyclePolicy.canBeginBackgroundExecution(
      backgroundGraceEnabled: backgroundGraceEnabled,
      localServiceIsRunning: localState == .running,
      appIsBackgrounded: appActivity == .background,
      hasPendingLocalWork: hasPendingLocalWork,
      isSystemBrowserHandoff: isHandoff,
      alreadyAttemptedThisActivation: backgroundAttemptedThisActivation
    )
    guard canBegin, !backgroundExecution.isActive, let generation = backgroundExecution.begin() else { return }
    backgroundAttemptedThisActivation = true
    backgroundExecutionPurpose = purpose
    let identifier = UIApplication.shared.beginBackgroundTask(withName: purpose == .localWork ? "Magpie local request" : "Magpie browser handoff") { [weak self] in
      Task { @MainActor [weak self] in
        self?.expireBackgroundGrace(generation: generation)
      }
    }
    guard identifier != .invalid else {
      _ = backgroundExecution.finish(generation: generation)
      backgroundExecutionPurpose = nil
      notice = "iOS 未授予本次有限后台处理时间；共享服务可能暂停。"
      return
    }
    backgroundTaskIdentifier = identifier
    graceWatch?.cancel()
    graceWatch = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self, self.backgroundExecution.activeGeneration == generation else { return }
        self.endBackgroundGraceIfLocalWorkIsComplete()
        guard self.backgroundExecution.activeGeneration == generation else { return }
        let remaining: TimeInterval? = NativeLifecyclePolicy.graceRemaining(system: UIApplication.shared.backgroundTimeRemaining)
        let delay: TimeInterval = remaining.map { min(10, max(1, $0)) } ?? 10
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      }
    }
  }

  private func expireBackgroundGrace(generation: Int) {
    guard finishBackgroundGrace(generation: generation) else { return }
    syncSupport()
    if hasPendingLocalWork && !gatewayContinuation.accepted {
      gatewayContinuation.reportLimitedTimeEnded()
    }
  }

  private func endBackgroundGraceIfLocalWorkIsComplete() {
    guard backgroundExecutionPurpose == .localWork, !hasPendingLocalWork,
          let generation = backgroundExecution.activeGeneration else { return }
    _ = finishBackgroundGrace(generation: generation)
  }

  private func finishSystemBrowserHandoff() {
    guard backgroundExecutionPurpose == .systemBrowserHandoff,
          let generation = backgroundExecution.activeGeneration else { return }
    _ = finishBackgroundGrace(generation: generation)
  }

  private func finishBackgroundGrace(generation: Int) -> Bool {
    guard backgroundExecution.finish(generation: generation) else { return false }
    graceWatch?.cancel()
    graceWatch = nil
    let identifier = backgroundTaskIdentifier
    backgroundTaskIdentifier = .invalid
    backgroundExecutionPurpose = nil
    if identifier != .invalid {
      UIApplication.shared.endBackgroundTask(identifier)
    }
    return true
  }

  private func endBackgroundGrace() {
    guard let generation = backgroundExecution.activeGeneration else { return }
    _ = finishBackgroundGrace(generation: generation)
  }

  private func applyIdleTimerPolicy() {
    UIApplication.shared.isIdleTimerDisabled = NativeLifecyclePolicy.shouldDisableIdleTimer(
      preferenceEnabled: keepScreenAwakeForLocalService,
      appIsForeground: sceneIsActive,
      localServiceIsRunning: localState == .running
    )
  }

  func openLocalView(_ view: String) {
    guard localState == .running, let localURL else {
      notice = "请先启动本地 Magpie 服务。"
      return
    }
    pageIsRemote = false
    pageDataStoreIdentifier = nil
    if !localWebSessionReady {
      pendingWebView = view
      pageURL = localURL
      pageIsLoading = true
      pageReloadRevision += 1
      return
    }
    pageURL = localURL
    pageIsLoading = false
    pendingWebView = nil
    openWebView(view)
  }

  func openWebView(_ view: String) {
    guard let command = NativePageCommand(rawValue: view), command.isPage else { return }
    guard let currentURL = pageURL else {
      pendingWebView = view
      return
    }
    guard !pageIsLoading else {
      pendingWebView = view
      return
    }
    guard var components = URLComponents(url: currentURL, resolvingAgainstBaseURL: false) else { return }
    let currentView: String? = components.queryItems?.first(where: { $0.name == "view" })?.value
    if currentView == view || (currentView == nil && view == "providers") {
      pendingWebView = nil
      return
    }
    components.queryItems = [URLQueryItem(name: "view", value: view), URLQueryItem(name: "locale", value: "zh")]
    guard let destination = components.url else { return }
    pendingWebView = nil
    pageURL = destination
    pageMessage = view == "plugins" ? "正在打开 Magpie 插件管理页面。" : "正在打开 Magpie 服务商页面。"
    pageProgress = 0
    pageIsLoading = true
    pageReloadRevision += 1
  }

  func pageSnapshot() -> NativePageSnapshot {
    NativePageSnapshot(url: pageURL, isRemote: pageIsRemote, dataStoreIdentifier: pageDataStoreIdentifier, message: pageMessage, pendingView: pendingWebView)
  }

  func restorePage(_ snapshot: NativePageSnapshot) {
    let needsReload = pageURL != snapshot.url || pageIsRemote != snapshot.isRemote || pageDataStoreIdentifier != snapshot.dataStoreIdentifier
    guard needsReload || pendingWebView != snapshot.pendingView else { return }
    pageURL = snapshot.url
    pageIsRemote = snapshot.isRemote
    pageDataStoreIdentifier = snapshot.dataStoreIdentifier
    pageMessage = snapshot.message
    pendingWebView = snapshot.pendingView
    if needsReload {
      pageProgress = 0
      pageIsLoading = snapshot.url != nil
      pageReloadRevision += 1
    }
  }

  func pageDidStart() {
    pageProgress = 0
    pageIsLoading = true
    pageMessage = "正在加载 Magpie。"
  }

  func pageProgressDidChange(_ progress: Double) {
    pageProgress = min(max(progress, 0), 1)
  }

  func pageDidFinish() {
    pageProgress = 1
    pageIsLoading = false
    if !pageIsRemote, let pageURL, let localURL, pageURL.host == localURL.host, pageURL.port == localURL.port {
      localWebSessionReady = true
    }
    pageMessage = pageIsRemote ? "远程 Magpie 页面已加载。" : "Magpie 页面已加载。"
    if let requestedView = pendingWebView {
      openWebView(requestedView)
    }
    endBackgroundGraceIfLocalWorkIsComplete()
  }

  func pageDidFail(_ error: Error) {
    pageIsLoading = false
    pageProgress = 0
    pageMessage = "无法加载 Magpie 页面，请检查连接后重试。"
    endBackgroundGraceIfLocalWorkIsComplete()
  }

  private var recoveryRevision: Int?

  func recoverTerminatedPage() {
    guard pageURL != nil else { return }
    if sceneIsActive {
      reloadPage()
    } else {
      recoveryRevision = pageReloadRevision
    }
  }

  func reloadPage() {
    guard pageURL != nil else { return }
    recoveryRevision = nil
    pageDidStart()
    pageReloadRevision += 1
  }

  func setNotice(_ value: String) {
    notice = value
  }

  func shareDownloadedFile(_ url: URL) {
    shareFileURL = url
    selectedDocumentURL = url
  }

  func saveRemoteConnection(name: String, endpoint: String, webKey: String, gatewayKey: String) throws {
    guard !isUITest else { throw NativeConnectionError.testMode }
    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanName.isEmpty else { throw NativeConnectionError.invalidName }
    var rawEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    var cleanWebKey = webKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if let components = URLComponents(string: rawEndpoint), components.queryItems?.contains(where: { $0.name == "k" }) == true {
      let parsed = try NativeEndpointPolicy.parseRemoteSignInLink(rawEndpoint)
      if !cleanWebKey.isEmpty && cleanWebKey != parsed.webKey {
        throw NativeConnectionError.invalidURL
      }
      rawEndpoint = parsed.endpoint.absoluteString
      cleanWebKey = parsed.webKey
    }
    let baseURL = try NativeEndpointPolicy.validatedBaseURL(rawEndpoint)
    let encoded = baseURL.absoluteString
    let existing = remoteConnections.first { $0.endpoint == encoded && $0.name == cleanName }
    let record = NativeConnection(id: existing?.id ?? UUID(), name: cleanName, endpoint: encoded)
    let cleanGatewayKey = gatewayKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanWebKey.isEmpty {
      guard NativeEndpointPolicy.isValidWebKey(cleanWebKey) else { throw NativeConnectionError.invalidURL }
      try credentialVault.write(cleanWebKey, for: record.id, kind: .webUI)
    }
    if !cleanGatewayKey.isEmpty {
      try credentialVault.write(cleanGatewayKey, for: record.id, kind: .gatewayAPI)
    }
    var updated = remoteConnections.filter { $0.id != record.id }
    updated.append(record)
    do {
      try repository.save(updated)
    } catch {
      if existing == nil {
        credentialVault.delete(for: record.id, kind: .webUI)
        credentialVault.delete(for: record.id, kind: .gatewayAPI)
      }
      throw NativeConnectionError.invalidResponse
    }
    remoteConnections = updated.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  func removeRemoteConnection(_ connection: NativeConnection) {
    guard !isUITest else { return }
    let updated = remoteConnections.filter { $0.id != connection.id }
    do {
      try repository.save(updated)
      credentialVault.delete(for: connection.id, kind: .webUI)
      credentialVault.delete(for: connection.id, kind: .gatewayAPI)
      remoteStatuses[connection.id] = nil
      remoteConnections = updated
    } catch {
      notice = "无法移除此连接。"
    }
  }

  func checkRemoteConnection(_ connection: NativeConnection) {
    guard !isUITest else {
      remoteStatuses[connection.id] = .failed("UI 测试模式已关闭远程网络。")
      return
    }
    guard let endpoint = URL(string: connection.endpoint) else {
      remoteStatuses[connection.id] = .failed(NativeConnectionError.invalidURL.localizedDescription)
      return
    }
    guard let gatewayKey = credentialVault.read(for: connection.id, kind: .gatewayAPI), !gatewayKey.isEmpty else {
      remoteStatuses[connection.id] = .needsGatewayCredential
      return
    }
    remoteStatuses[connection.id] = .connecting
    Task { [weak self] in
      let result = await Self.performRemoteCheck(endpoint: endpoint, gatewayKey: gatewayKey)
      guard let self else { return }
      switch result {
      case .success(let remoteResult):
        self.remoteStatuses[connection.id] = .connected(modelCount: remoteResult.modelCount)
      case .failure(let error):
        self.remoteStatuses[connection.id] = .failed(error.localizedDescription)
      }
    }
  }

  @discardableResult
  func openRemote(_ connection: NativeConnection, requestedView: String? = nil) -> Bool {
    guard !isUITest, let endpoint = URL(string: connection.endpoint) else {
      notice = isUITest ? "UI 测试模式已关闭远程网络。" : "远程地址无效。"
      return false
    }
    guard let webKey = credentialVault.read(for: connection.id, kind: .webUI), !webKey.isEmpty else {
      notice = "此实例尚未保存 Web 管理密钥。请添加登录链接或 Web 管理密钥。"
      return false
    }
    guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
      notice = "远程地址无效。"
      return false
    }
    components.queryItems = [URLQueryItem(name: "k", value: webKey), URLQueryItem(name: "locale", value: "zh")]
    guard let url = components.url else {
      notice = "远程地址无效。"
      return false
    }
    pendingWebView = requestedView
    pageURL = url
    pageIsRemote = true
    pageDataStoreIdentifier = connection.id
    pageMessage = "正在打开远程 Magpie。Web 管理密钥只会发送到此实例的来源。"
    pageProgress = 0
    pageIsLoading = true
    return true
  }

  private var needsInboxScan = false

  private func processSharedInbox() {
    needsInboxScan = !isUITest
    advanceIncomingItems()
  }

  func advanceIncomingItems() {
    guard sceneIsActive, appActivity == .foreground, !shareInboxInFlight, !isImportingLocalPlugin, !pluginFilePickerIsVisible,
          !incomingSheetActive, pendingIncomingPlugin == nil, pendingImport == nil,
          pendingRemoteLink == nil, pendingExternalURL == nil, notice == nil else { return }
    guard localState == .running else {
      if (isFailure || (localState == .stopped && coreStartAttempted)), !incomingURLs.isEmpty || incomingItem != nil {
        incomingURLs.removeAll()
        incomingItem = nil
        notice = "本机服务未能启动。请重新打开 Magpie，再选择文件或导入链接。"
      }
      return
    }
    if let item = incomingItem {
      incomingItem = nil
      switch item {
      case .plugin(let plugin):
        if let file = plugin.inboxFile { processedShareInboxPaths.insert(file.path) }
        incomingSheetActive = true
        pendingIncomingPlugin = plugin
      case .link(let url, let inboxFile):
        guard !pluginScreenIsVisible else {
          incomingItem = item
          return
        }
        if let file = inboxFile { processedShareInboxPaths.insert(file.path) }
        presentIncomingLink(url, inboxFile: inboxFile)
      case .failure(let message, let inboxFile):
        if let file = inboxFile { processedShareInboxPaths.insert(file.path) }
        notice = inboxFile == nil ? message : message + "\n原文件已保留在分享收件箱。"
      }
      return
    }
    guard !incomingURLs.isEmpty || (needsInboxScan && !pluginScreenIsVisible) else { return }
    let url = incomingURLs.isEmpty ? nil : incomingURLs.removeFirst()
    let ignored = processedShareInboxPaths
    if url == nil { needsInboxScan = false }
    shareInboxInFlight = true
    Task { [weak self] in
      let item = await Task.detached(priority: .userInitiated) { () -> NativeIncomingItem? in
        if let url {
          return url.isFileURL ? NativeIncomingReader.read(url, fromInbox: false) : .link(url, inboxFile: nil)
        }
        do {
          guard let file = try NativeIncomingReader.nextFile(excluding: ignored) else { return nil }
          return NativeIncomingReader.read(file, fromInbox: true)
        } catch {
          return .failure("无法读取分享收件箱。请在 Magpie 的插件页选择“导入插件”。", inboxFile: nil)
        }
      }.value
      guard let self else { return }
      self.shareInboxInFlight = false
      self.incomingItem = item
      if url == nil, let item {
        switch item {
        case .failure(_, nil): break
        default: self.needsInboxScan = true
        }
      }
      self.advanceIncomingItems()
    }
  }

  func confirmIncomingPlugin(_ plugin: NativeIncomingPlugin) {
    guard pendingIncomingPlugin?.id == plugin.id else { return }
    pendingIncomingPlugin = nil
    let completion: (Bool) -> Void = { [weak self] succeeded in
      guard let self else { return }
      if succeeded {
        self.removeSharedFile(plugin.inboxFile)
      } else if plugin.inboxFile != nil {
        self.notice = (self.notice ?? "插件未能导入。") + "\n原文件已保留在分享收件箱。"
      } else if self.notice == nil {
        self.notice = "插件未能导入，请稍后重新选择文件。"
      }
    }
    switch plugin.content {
    case .script(let script):
      importLocalPlugin(name: script.fileName, source: script.source, completion: completion)
    case .bundle(let data, let fileName):
      importLocalPluginBundle(data: data, fileName: fileName, completion: completion)
    }
  }

  func deferIncomingPlugin() {
    pendingIncomingPlugin = nil
  }

  func cancelIncomingPlugin() {
    guard let plugin = pendingIncomingPlugin else { return }
    pendingIncomingPlugin = nil
    removeSharedFile(plugin.inboxFile)
  }

  func incomingSheetDidDismiss() {
    incomingSheetActive = false
    advanceIncomingItems()
  }

  private func removeSharedFile(_ file: URL?) {
    guard let file else { return }
    Task.detached(priority: .utility) {
      try? FileManager.default.removeItem(at: file)
    }
  }

  private func removePendingSharedInboxFile() {
    removeSharedFile(pendingSharedInboxFile)
    pendingSharedInboxFile = nil
  }

  func handleIncomingURL(_ url: URL) {
    guard url.scheme != NativeLoginPolicy.callbackScheme else { return }
    if !url.isFileURL, url.scheme?.lowercased() != "magpie", !incomingSheetActive,
       pendingExternalURL == nil, pendingRemoteLink == nil, pendingImport == nil, notice == nil {
      presentIncomingLink(url, inboxFile: nil)
      return
    }
    incomingURLs.append(url)
    if localState == .stopped { startLocalIfNeeded() }
    advanceIncomingItems()
  }

  private func presentIncomingLink(_ url: URL, inboxFile: URL?) {
    if url.scheme?.lowercased() == "magpie" {
      pendingSharedInboxFile = inboxFile
      incomingSheetActive = true
      pendingImport = Self.makeImportPreview(from: url)
      return
    }
    if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
       components.queryItems?.contains(where: { $0.name == "k" }) == true {
      do {
        let parsed = try NativeEndpointPolicy.parseRemoteSignInLink(url.absoluteString)
        pendingSharedInboxFile = inboxFile
        incomingSheetActive = true
        pendingRemoteLink = NativeRemoteSignInPreview(endpoint: parsed.endpoint, webKey: parsed.webKey)
      } catch {
        notice = "登录链接无效或包含不支持的查询参数。"
      }
      return
    }
    if inboxFile != nil, NativeBrowserURLPolicy.externalDestination(from: url) == nil {
      notice = "分享链接格式无效，原文件已保留在分享收件箱。"
      return
    }
    requestExternalURL(url)
    if pendingExternalURL == url { removeSharedFile(inboxFile) }
  }

  func confirmRemoteSignInLink(_ preview: NativeRemoteSignInPreview) {
    guard pendingRemoteLink?.id == preview.id else { return }
    pendingRemoteLink = nil
    defer { pendingSharedInboxFile = nil }
    do {
      try saveRemoteConnection(name: preview.host, endpoint: preview.endpoint.absoluteString, webKey: preview.webKey, gatewayKey: "")
      guard let connection = remoteConnections.first(where: { $0.endpoint == preview.endpoint.absoluteString }) else {
        notice = "远程实例未能保存。"
        return
      }
      if openRemote(connection) { removePendingSharedInboxFile() }
    } catch {
      notice = error.localizedDescription
    }
  }

  func cancelRemoteSignInLink() {
    guard pendingRemoteLink != nil else { return }
    pendingRemoteLink = nil
    removePendingSharedInboxFile()
  }

  func localGatewayCACertificateFile() -> URL? {
    guard !localGatewayInfo.caCertificate.isEmpty else { return nil }
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("Magpie-LAN-CA-\(UUID().uuidString).crt")
    do {
      try Data(localGatewayInfo.caCertificate.utf8).write(to: fileURL, options: .atomic)
      return fileURL
    } catch {
      notice = "无法准备 Magpie TLS CA 证书文件。"
      return nil
    }
  }

  func hideLocalGatewayAPIKey() {
    keyRequest += 1
    revealedLocalGatewayAPIKey = nil
  }

  func refreshLocalGatewayInfo(revealAPIKey: Bool = false) {
    guard localState == .running, !isConfiguringLocalGateway, !revealAPIKey || !isUITest else { return }
    hideLocalGatewayAPIKey()
    let generation: Int = keyRequest
    worker.async { [weak self] in
      let result = Self.readLocalGatewayInfo(reveal: revealAPIKey)
      Task { @MainActor [weak self] in
        guard let self, self.localState == .running, !self.isConfiguringLocalGateway else { return }
        switch result {
        case .success(let info):
          var safeInfo: NativeLocalGatewayInfo = info
          let secret: String = safeInfo.apiKey
          safeInfo.apiKey = ""
          self.localGatewayInfo = safeInfo
          if revealAPIKey, self.keyRequest == generation, self.appActivity == .foreground, !secret.isEmpty {
            self.revealedLocalGatewayAPIKey = secret
          }
        case .failure(let failure):
          self.notice = failure.message
        }
      }
    }
  }

  func configureLocalGateway(host: String, port: String, enabled: Bool, rotateKey: Bool = false) {
    guard localState == .running, !isUITest else {
      notice = "请先启动本机 Magpie 服务。"
      return
    }
    guard !isConfiguringLocalGateway else { return }
    isConfiguringLocalGateway = true
    hideLocalGatewayAPIKey()
    worker.async { [weak self] in
      let result = Self.setLocalGateway(host: host, port: port, enabled: enabled, rotateKey: rotateKey)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isConfiguringLocalGateway = false
        self.endBackgroundGraceIfLocalWorkIsComplete()
        guard self.localState == .running else { return }
        switch result {
        case .success(let info):
          self.localGatewayInfo = info
          if info.error.isEmpty && rotateKey {
            self.notice = "已生成新的网关密钥，请更新使用它的客户端。"
          }
        case .failure(let failure):
          self.notice = failure.message
        }
      }
    }
  }

  nonisolated private static func readLocalGatewayInfo(reveal: Bool) -> Result<NativeLocalGatewayInfo, NativePluginImportFailure> {
    guard let response = MagpieLocalGatewayInfo(reveal ? 1 : 0) else {
      return .failure(NativePluginImportFailure(message: "无法读取本机网关状态。"))
    }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let info = try? JSONDecoder().decode(NativeLocalGatewayInfo.self, from: data) else {
      return .failure(NativePluginImportFailure(message: "本机网关返回了无效状态。"))
    }
    return .success(info)
  }

  nonisolated private static func setLocalGateway(host: String, port: String, enabled: Bool, rotateKey: Bool) -> Result<NativeLocalGatewayInfo, NativePluginImportFailure> {
    let response: UnsafeMutablePointer<CChar>? = host.withCString { hostPointer in
      port.withCString { portPointer in
        MagpieSetLocalGateway(
          UnsafeMutablePointer(mutating: hostPointer),
          UnsafeMutablePointer(mutating: portPointer),
          CInt(enabled ? 1 : 0),
          CInt(rotateKey ? 1 : 0)
        )
      }
    }
    guard let response else {
      return .failure(NativePluginImportFailure(message: "本机网关配置没有返回结果。"))
    }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let info = try? JSONDecoder().decode(NativeLocalGatewayInfo.self, from: data) else {
      return .failure(NativePluginImportFailure(message: "本机网关配置返回了无效结果。"))
    }
    return .success(info)
  }

  func importLocalPlugin(name: String, source: String, completion: ((Bool) -> Void)? = nil) {
    guard localState == .running else {
      notice = "请先启动本机 Magpie 服务，再导入插件。"
      completion?(false)
      return
    }
    guard !isImportingLocalPlugin else {
      completion?(false)
      return
    }
    do {
      _ = try NativePluginFilePolicy.decode(fileName: name, data: Data(source.utf8))
    } catch {
      notice = error.localizedDescription
      completion?(false)
      return
    }
    isImportingLocalPlugin = true
    worker.async { [weak self] in
      let result = Self.importPluginCore(name: name, source: source)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isImportingLocalPlugin = false
        self.endBackgroundGraceIfLocalWorkIsComplete()
        switch result {
        case .success(let outcome):
          self.openLocalView("plugins")
          self.notice = outcome.enabled
            ? "已导入本机插件，当前为启用状态：\(outcome.name)"
            : "本机插件已导入，保留原有停用状态：\(outcome.name)"
          completion?(true)
        case .failure(let failure):
          self.notice = failure.message
          completion?(false)
        }
      }
    }
  }

  func importLocalPluginBundle(data archive: Data, fileName: String, completion: ((Bool) -> Void)? = nil) {
    guard localState == .running else {
      notice = "请先启动本机 Magpie 服务，再导入插件。"
      completion?(false)
      return
    }
    guard !isImportingLocalPlugin else {
      completion?(false)
      return
    }
    do {
      try NativePluginBundlePolicy.validate(fileName: fileName, data: archive)
    } catch {
      notice = error.localizedDescription
      completion?(false)
      return
    }
    let isSource: Bool = NativePluginBundlePolicy.isStandalone(fileName) && !archive.starts(with: [0x50, 0x4B, 0x03, 0x04])
    isImportingLocalPlugin = true
    worker.async { [weak self] in
      let result = Self.importPluginBundleCore(archive: archive, isSource: isSource)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isImportingLocalPlugin = false
        self.endBackgroundGraceIfLocalWorkIsComplete()
        switch result {
        case .success(let outcome):
          self.openLocalView("plugins")
          self.notice = outcome.enabled
            ? "插件包已安全打包并登记；本机支持其中工具、API Key 与兼容的 OAuth Provider。"
            : "插件包已打包并登记，但保留原有停用状态；本机支持范围包括工具和部分 Provider 接口。"
          completion?(true)
        case .failure(let failure):
          self.notice = failure.message
          completion?(false)
        }
      }
    }
  }

  func confirmImport(_ preview: NativeImportPreview) {
    guard pendingImport?.id == preview.id, preview.rejection == nil else { return }
    pendingImport = nil
    defer { pendingSharedInboxFile = nil }
    guard localState == .running, let localURL else {
      notice = "请先启动本地 Magpie 服务，再导入链接。"
      return
    }
    let response: UnsafeMutablePointer<CChar>? = preview.source.absoluteString.withCString { (value: UnsafePointer<CChar>) in
      MagpieImportURL(UnsafeMutablePointer(mutating: value))
    }
    guard let response else {
      notice = "无法准备此导入链接。"
      return
    }
    defer { MagpieFree(response) }
    let data: Data = Data(String(cString: response).utf8)
    guard let result: [String: Any] = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let path: String = result["url"] as? String,
          path.hasPrefix("/?view="),
          let destination: URL = URL(string: path, relativeTo: localURL)?.absoluteURL,
          destination.host == localURL.host,
          destination.port == localURL.port else {
      notice = "无法打开此导入链接，请检查链接格式。"
      return
    }
    pageURL = destination
    pageIsRemote = false
    pageDataStoreIdentifier = nil
    pageReloadRevision += 1
    pageMessage = "请在 Magpie 原版导入页面检查内容并确认保存。"
    removePendingSharedInboxFile()
  }

  func cancelImport() {
    guard pendingImport != nil else { return }
    pendingImport = nil
    removePendingSharedInboxFile()
  }

  func requestExternalURL(_ url: URL) {
    guard ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else {
      notice = "不支持此链接类型。"
      return
    }
    pendingExternalURL = url
  }

  var canUseSystemLogin: Bool {
    guard !pageIsRemote, localState == .running, let url = pendingExternalURL else { return false }
    return NativeLoginPolicy.accepts(url)
  }

  func beginSystemLogin() {
    guard canUseSystemLogin, let url = pendingExternalURL else { return }
    pendingExternalURL = nil
    prepareSystemBrowserHandoff(fromLocalPage: true)
    systemLogin.open(url) { [weak self] message in
      guard let self else { return }
      self.finishSystemBrowserHandoff()
      self.notice = message
    }
  }

  func confirmExternalURL() {
    guard let url = pendingExternalURL else { return }
    pendingExternalURL = nil
    openInSystemBrowser(url, fromLocalPage: !pageIsRemote && localState == .running)
  }

  private func prepareSystemBrowserHandoff(fromLocalPage: Bool) {
    guard NativeLifecyclePolicy.canPrepareSystemBrowserHandoff(
      backgroundGraceEnabled: backgroundGraceEnabled,
      appIsForeground: sceneIsActive,
      localServiceIsRunning: localState == .running,
      sourceIsLocal: fromLocalPage
    ) else { return }
    beginBackgroundGraceIfNeeded(for: .systemBrowserHandoff, allowForegroundHandoff: true)
  }

  func cancelExternalURL() {
    pendingExternalURL = nil
  }

  func selectDocument(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      selectedDocumentURL = urls.first
      if urls.count > 1 {
        notice = "已选择 \(urls.count) 个文件，可分享第一个文件。"
      } else if let url = urls.first {
        notice = "已选择 \(url.lastPathComponent)，可以分享；尚未导入或修改 Magpie 配置。"
      }
    case .failure(let error):
      if !(error is CancellationError) {
        notice = "无法读取所选文件。"
      }
    }
  }

  func clearNotice() {
    notice = nil
  }

  private var isFailure: Bool {
    if case .failed = localState { return true }
    return false
  }

  nonisolated private static func importPluginCore(name: String, source: String) -> Result<NativePluginImportOutcome, NativePluginImportFailure> {
    let response: UnsafeMutablePointer<CChar>? = name.withCString { namePointer in
      source.withCString { sourcePointer in
        MagpieImportPlugin(UnsafeMutablePointer(mutating: namePointer), UnsafeMutablePointer(mutating: sourcePointer))
      }
    }
    guard let response else {
      return .failure(NativePluginImportFailure(message: "本机插件导入未返回结果。"))
    }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .failure(NativePluginImportFailure(message: "本机插件导入返回了无效结果。"))
    }
    if let error = result["error"] as? String, !error.isEmpty {
      return .failure(NativePluginImportFailure(message: error))
    }
    guard result["url"] as? String == "/?view=plugins",
          let name = result["name"] as? String, !name.isEmpty,
          let spec = result["spec"] as? String, !spec.isEmpty,
          let enabled = result["enabled"] as? Bool else {
      return .failure(NativePluginImportFailure(message: "本机插件未能登记到 Magpie。"))
    }
    return .success(NativePluginImportOutcome(name: name, spec: spec, enabled: enabled))
  }

  nonisolated private static func importPluginBundleCore(archive: Data, isSource: Bool) -> Result<NativePluginImportOutcome, NativePluginImportFailure> {
    let response: UnsafeMutablePointer<CChar>? = archive.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
      guard let baseAddress = buffer.baseAddress else { return nil }
      return MagpieImportPluginBundle(baseAddress, CInt(archive.count), isSource ? 1 : 0)
    }
    guard let response else {
      return .failure(NativePluginImportFailure(message: "本机插件包导入未返回结果。"))
    }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .failure(NativePluginImportFailure(message: "本机插件包导入返回了无效结果。"))
    }
    if let error = result["error"] as? String, !error.isEmpty {
      return .failure(NativePluginImportFailure(message: error))
    }
    guard result["url"] as? String == "/?view=plugins",
          let name = result["name"] as? String, !name.isEmpty,
          let spec = result["spec"] as? String, !spec.isEmpty,
          let enabled = result["enabled"] as? Bool else {
      return .failure(NativePluginImportFailure(message: "本机插件包未能登记到 Magpie。"))
    }
    return .success(NativePluginImportOutcome(name: name, spec: spec, enabled: enabled))
  }

  nonisolated private static func startCore(rootPath: String) -> Result<URL, NativeCoreStartFailure> {
    do {
      try FileManager.default.createDirectory(atPath: rootPath, withIntermediateDirectories: true)
    } catch {
      return .failure(NativeCoreStartFailure(message: "无法准备 Magpie 私有存储空间。"))
    }
    let response: UnsafeMutablePointer<CChar>? = rootPath.withCString { path in
      MagpieStart(UnsafeMutablePointer(mutating: path))
    }
    guard let response else {
      return .failure(NativeCoreStartFailure(message: "本地 Magpie 核心启动失败。"))
    }
    defer { MagpieFree(response) }
    let responseString = String(cString: response)
    guard let data = responseString.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .failure(NativeCoreStartFailure(message: "本地核心返回了无效状态。"))
    }
    if let rawError = object["error"] as? String, !rawError.isEmpty {
      return .failure(NativeCoreStartFailure(message: "本地 Magpie 核心启动失败，请检查 App 私有目录。"))
    }
    guard let rawURL = object["url"] as? String,
          let url = URL(string: rawURL),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "http",
          let host = components.host?.lowercased(),
          ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
          components.queryItems?.contains(where: { $0.name == "k" && !($0.value ?? "").isEmpty }) == true else {
      return .failure(NativeCoreStartFailure(message: "本地核心返回的地址不安全或不完整。"))
    }
    guard var localizedComponents = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return .failure(NativeCoreStartFailure(message: "本地核心返回的地址无效。"))
    }
    localizedComponents.queryItems = (localizedComponents.queryItems ?? []).filter { !["locale", "view"].contains($0.name) } + [URLQueryItem(name: "locale", value: "zh"), URLQueryItem(name: "view", value: "providers")]
    guard let localizedURL = localizedComponents.url else {
      return .failure(NativeCoreStartFailure(message: "无法设置 Magpie 简体中文界面。"))
    }
    return .success(localizedURL)
  }

  private static func performRemoteCheck(endpoint: URL, gatewayKey: String) async -> Result<NativeRemoteResult, NativeConnectionError> {
    var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
    let prefix = components?.path ?? ""
    components?.path = prefix + "/v1/models"
    guard let url = components?.url else { return .failure(.invalidURL) }
    var request = URLRequest(url: url, timeoutInterval: 12)
    request.httpMethod = "GET"
    request.setValue("Bearer \(gatewayKey)", forHTTPHeaderField: "Authorization")
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
      guard (200..<300).contains(http.statusCode) else {
        return .failure(http.statusCode == 401 || http.statusCode == 403 ? .serverRejected : .network)
      }
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let models = object?["data"] as? [Any]
      return .success(NativeRemoteResult(modelCount: models?.count))
    } catch is CancellationError {
      return .failure(.network)
    } catch {
      return .failure(.network)
    }
  }

  private static func makeImportPreview(from url: URL) -> NativeImportPreview {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "magpie" else {
      return NativeImportPreview(source: URL(string: "magpie://import")!, name: "无效链接", endpoints: [], modelNames: [], containsCredential: false, rejection: "这不是有效的 Magpie 导入链接。")
    }
    let action = components.host?.lowercased() ?? components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    if ["plugin", "group", "rule", "instructions"].contains(action) {
      return NativeImportPreview(source: url, name: action.capitalized, endpoints: [], modelNames: [], containsCredential: false, rejection: nil)
    }
    guard action == "import" else {
      return NativeImportPreview(source: url, name: "不支持的 Magpie 链接", endpoints: [], modelNames: [], containsCredential: false, rejection: "Magpie 不支持此链接类型。")
    }
    let values = components.queryItems ?? []
    let allowed = Set(["preset", "region", "name", "id", "key", "chat", "responses", "anthropic", "gemini", "models", "catalog", "website", "keys", "icon", "balance", "balance_path", "balance_method"])
    guard values.allSatisfy({ allowed.contains($0.name) }),
          !values.contains(where: { $0.value == nil }) else {
      return NativeImportPreview(source: url, name: "无效的导入链接", endpoints: [], modelNames: [], containsCredential: false, rejection: "链接包含不支持或格式错误的参数。")
    }
    let map = Dictionary(values.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    let name = map["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let preset = map["preset"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let endpoints = ["chat", "responses", "anthropic", "gemini"].compactMap { key -> String? in
      guard let value = map[key], !value.isEmpty else { return nil }
      return value
    }
    if preset?.isEmpty != false && (name?.isEmpty != false || endpoints.isEmpty) {
      return NativeImportPreview(source: url, name: name ?? "无效服务商", preset: preset, endpoints: endpoints, modelNames: [], containsCredential: map["key"]?.isEmpty == false, rejection: "链接缺少服务商预设，或缺少名称与服务地址。")
    }
    if endpoints.contains(where: { !NativeEndpointPolicy.isAllowedImportEndpoint($0) }) {
      return NativeImportPreview(source: url, name: name ?? preset ?? "服务商", preset: preset, endpoints: endpoints, modelNames: [], containsCredential: map["key"]?.isEmpty == false, rejection: "服务地址无效，或向公共主机使用了不安全的 HTTP。")
    }
    let models = (map["models"] ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    return NativeImportPreview(source: url, name: name?.isEmpty == false ? name! : (preset ?? "服务商"), preset: preset, endpoints: endpoints, modelNames: models, containsCredential: map["key"]?.isEmpty == false, rejection: nil)
  }
}
