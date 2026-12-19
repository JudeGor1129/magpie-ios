import AVFoundation
import Combine
#if DEBUG && targetEnvironment(simulator)
import CryptoKit
#endif
import Darwin
import Foundation
import SwiftUI
import UIKit

final class NativeLocalWeb: NSObject, URLSessionTaskDelegate {
  private static func loopback(_ url: URL) -> URLComponents? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "http", let host = parts.host?.lowercased(),
          ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
          let port = parts.port, (1...65535).contains(port),
          parts.user == nil, parts.password == nil, parts.percentEncodedPath == "/" else { return nil }
    return parts
  }

  static func matches(base: URL, target: URL) -> Bool {
    guard let source = loopback(base), let page = loopback(target) else { return false }
    return source.host?.lowercased() == page.host?.lowercased() && source.port == page.port
  }

  static func authenticatedURL(base: URL, target: URL) -> URL? {
    guard matches(base: base, target: target), var page = loopback(target),
          let key = loopback(base)?.queryItems?.first(where: { $0.name == "k" && $0.value?.isEmpty == false }) else { return nil }
    page.queryItems = (page.queryItems ?? []).filter { $0.name != "k" } + [key]
    return page.url
  }

  static func syncURL(base: URL, ready: Bool) -> URL? {
    guard var parts: URLComponents = loopback(base) else { return nil }
    parts.fragment = nil
    parts.queryItems = [URLQueryItem(name: "view", value: "settings"), URLQueryItem(name: "tab", value: "sync"), URLQueryItem(name: "locale", value: "zh")]
    guard let page: URL = parts.url else { return nil }
    return ready ? page : authenticatedURL(base: base, target: page)
  }

  static func probeRequest(_ base: URL) -> URLRequest? {
    guard var source = loopback(base) else { return nil }
    source.path = "/manifest.json"
    source.query = nil
    source.fragment = nil
    guard let url = source.url else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
    request.httpMethod = "HEAD"
    request.httpShouldHandleCookies = false
    return request
  }

  static func responds(_ base: URL) async -> Bool {
    guard let request = probeRequest(base) else { return false }
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = request.timeoutInterval
    let session = URLSession(configuration: config, delegate: NativeLocalWeb(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    guard let (_, response) = try? await session.data(for: request),
          let http = response as? HTTPURLResponse else { return false }
    return http.url == request.url && http.statusCode == 200
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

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
      if localState == .running {
        if pluginScreenIsVisible { plugins.setVisible(true) }
        processSharedInbox()
      }
    }
  }
  @Published private(set) var localURL: URL?
  private let pageStores: NativePageDataStores
  let home: NativePageSession
  let plugins: NativePageSession
  @Published private(set) var pluginImportRevision: Int = 0
  var pageDataStoreIdentifier: UUID? { home.pageDataStoreIdentifier }
  @Published private(set) var pageTheme: NativePageTheme = .system

  func applyPageTheme(_ theme: NativePageTheme) {
    guard pageTheme != theme else { return }
    pageTheme = theme
  }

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
  private var gatewayEvents: AnyCancellable?
  private static let workNotification: Notification.Name = Notification.Name("MagpieLocalWorkChanged")

  private func observeGateway() {
    gatewayEvents = NotificationCenter.default.publisher(for: Self.workNotification).sink { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.gatewayContinuation.batch != nil else { return }
        self.gatewayContinuation.refreshPending()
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
  private(set) var localWebSessionReady = false
  private(set) var sceneIsActive = false
  private var backgroundTaskIdentifier: UIBackgroundTaskIdentifier = .invalid
  private var backgroundExecution = NativeBackgroundExecutionWindow()
  private var backgroundExecutionPurpose: NativeBackgroundExecutionPurpose?
  private var backgroundAttemptedThisActivation = false

  init() {
    let stores = NativePageDataStores()
    pageStores = stores
    home = NativePageSession(plugins: false, stores: stores)
    plugins = NativePageSession(plugins: true, stores: stores)
    let environment: [String: String] = ProcessInfo.processInfo.environment
    let testing: Bool = environment["MAGPIE_UI_TEST"] != nil
    isUITest = testing
    NativeBackgroundSupport.migrateDefaults(.standard)
    backgroundGraceEnabled = !testing && (UserDefaults.standard.object(forKey: "backgroundGraceEnabled") as? Bool ?? true)
    keepScreenAwakeForLocalService = !testing && (UserDefaults.standard.object(forKey: "keepScreenAwakeForLocalService") as? Bool ?? false)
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
    #if DEBUG && targetEnvironment(simulator)
    if testing, environment["MAGPIE_UI_LONG_PROVIDERS"] == "1" {
      let directory: URL = baseURL.appendingPathComponent("config/magpie", isDirectory: true)
      let providers: [[String: Any]] = (1...48).map { index in
        ["id": "fixture-\(index)", "name": "列表供应商 \(index)", "chat": "https://fixture-\(index).invalid/v1/chat/completions", "models": ["fixture-\(index)"]]
      }
      do {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data: Data = try JSONSerialization.data(withJSONObject: ["providers": providers])
        try data.write(to: directory.appendingPathComponent("providers.json"), options: .atomic)
      } catch {
        preconditionFailure("无法准备供应商列表测试数据")
      }
    }
    #endif
    storageRoot = baseURL
    let connectionRepository: NativeConnectionRepository = NativeConnectionRepository(rootURL: baseURL)
    repository = connectionRepository
    remoteConnections = testing ? [] : connectionRepository.load()
    home.host = self
    plugins.host = self
    home.setVisible(true)
    if !testing { observeGateway() }
    webShare.onConfigurationFinished = { [weak self] in
      self?.endBackgroundGraceIfLocalWorkIsComplete()
    }
  }

  var foregroundNotice: String? {
    guard localState == .running else { return nil }
    return backgroundGraceEnabled
      ? "本机服务保持监听，空闲时不会主动停止。iOS 挂起应用后无法接收新请求。"
      : "后台任务已关闭。iOS 挂起应用后无法接收新请求。"
  }

  func localSessionExpired() {
    localWebSessionReady = false
  }

  func finished(_ page: NativePageSession) {
    if !page.pageIsRemote, localState == .running, let base = localURL, let url = page.pageURL,
       NativeLocalWeb.matches(base: base, target: url) {
      localWebSessionReady = true
      if page === home { plugins.schedulePreload() }
    }
    finishLocalPageWork()
  }

  func finishLocalPageWork() {
    endBackgroundGraceIfLocalWorkIsComplete()
  }

  #if DEBUG && targetEnvironment(simulator)
  nonisolated private static func testPageArchive() -> Data? {
    let environment = ProcessInfo.processInfo.environment
    guard environment["MAGPIE_UI_TEST"] == "1",
          let archive = environment["MAGPIE_UI_ORIGINAL_PAGE"].flatMap({ Data(base64Encoded: $0) }),
          archive.count == 11757,
          SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == "23dac0bdca240fe4b52f76203bf8ba4526d46ae8f75d412c15ec249b6c65a059" else { return nil }
    return archive
  }

  func importTestPage() {
    if let data = Self.testPageArchive() { importLocalPluginBundle(data: data, fileName: "ChatGPT-Usage-1.1.0.zip") }
  }
  #endif

  private func importedPlugin() {
    if !plugins.pageIsRemote { plugins.refreshData() }
    if !home.pageIsRemote { home.refreshData() }
    pluginImportRevision += 1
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
    if !home.pageIsRemote {
      home.begin(nil, message: "正在启动本地 Magpie 服务。")
      home.pageDidStart()
    }
    worker.async { [weak self] in
      let result = Self.startCore(rootPath: rootPath)
      #if DEBUG && targetEnvironment(simulator)
      if case .success = result, ProcessInfo.processInfo.environment["MAGPIE_UI_HOT_IMPORT"] == nil, let archive = Self.testPageArchive() {
        _ = Self.importPluginBundleCore(archive: archive, isSource: false)
      }
      #endif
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
          if !self.home.pageIsRemote { self.home.begin(url, message: "正在加载本地 Magpie 页面。") }
          self.localState = .running
          self.refreshLocalGatewayInfo()
          self.applyIdleTimerPolicy()
          if self.appActivity == .background {
            self.beginBackgroundGraceIfNeeded(for: .localWork)
          }
        case .failure(let failure):
          self.localState = .failed(failure.message)
          if !self.home.pageIsRemote { self.home.begin(nil, message: failure.message) }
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
    localWebSessionReady = false
    localState = .stopping
    applyIdleTimerPolicy()
    for page in [home, plugins] where !page.pageIsRemote {
      page.begin(nil, message: "本地服务已停止。请退出并重新打开 App 后再启动核心。")
    }
    localURL = nil
    worker.async { [weak self] in
      MagpieStop()
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.localState = .stopped
      }
    }
  }

  func updateActivity(_ phase: ScenePhase) {
    switch phase {
    case .active:
      let resuming = appActivity == .background
      sceneIsActive = true
      appActivity = .foreground
      syncSupport()
      backgroundSupport.resumeIfNeeded()
      endBackgroundGrace()
      backgroundAttemptedThisActivation = false
      home.synchronize(resuming: resuming)
      plugins.synchronize(resuming: resuming)
      webShare.refreshIfEnabled()
      refreshLocalGatewayInfo()
      if case .restoreMissingLocalPage = NativeLifecyclePolicy.foregroundPageAction(
        currentPageExists: home.pageURL != nil,
        localPageCanBeRestored: localState == .running && localURL != nil
      ), let localURL {
        home.begin(localURL, message: "正在加载本地 Magpie 页面。")
      }
      applyIdleTimerPolicy()
      processSharedInbox()
    case .background:
      sceneIsActive = false
      appActivity = .background
      home.synchronize()
      plugins.synchronize()
      syncSupport()
      webShare.hideKey()
      hideLocalGatewayAPIKey()
      applyIdleTimerPolicy()
      beginBackgroundGraceIfNeeded(for: .localWork)
    case .inactive:
      sceneIsActive = false
      home.pauseRecovery()
      plugins.pauseRecovery()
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
      pageIsLocal: !home.pageIsRemote,
      pageIsLoading: home.pageIsLoading || (pluginScreenIsVisible && plugins.showsWeb && !plugins.pageIsRemote && plugins.pageIsLoading),
      configurationWriteActive: isConfiguringLocalGateway || webShare.isConfiguring,
      pluginImportActive: isImportingLocalPlugin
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
    let identifier = UIApplication.shared.beginBackgroundTask(withName: purpose == .localWork ? "Magpie local changes" : "Magpie browser handoff") { [weak self] in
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
  }

  private func expireBackgroundGrace(generation: Int) {
    guard finishBackgroundGrace(generation: generation) else { return }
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

  func setNotice(_ value: String) {
    notice = value
  }

  func shareDownloadedFile(_ url: URL) {
    shareFileURL = url
    selectedDocumentURL = url
  }

  @discardableResult
  func saveRemoteConnection(name: String, endpoint: String, webKey: String, gatewayKey: String) throws -> NativeConnection {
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
      let resetTemporarySession: Bool
      if #unavailable(iOS 17.0), existing != nil {
        resetTemporarySession = credentialVault.read(for: record.id, kind: .webUI) != cleanWebKey
      } else {
        resetTemporarySession = false
      }
      try credentialVault.write(cleanWebKey, for: record.id, kind: .webUI)
      if resetTemporarySession {
        closeRemotePages(for: record.id, message: "Web 管理密钥已更新，请重新打开远程实例。")
      }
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
    return record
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
      closeRemotePages(for: connection.id, message: "该连接已移除。")
    } catch {
      notice = "无法移除此连接。"
    }
  }

  private func closeRemotePages(for id: UUID, message: String) {
    pageStores.removeTemporaryStore(for: id)
    for page in [home, plugins] where page.pageDataStoreIdentifier == id {
      page.closeRemoteView(message: message)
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
    guard !isUITest, remoteConnections.contains(connection), let endpoint = URL(string: connection.endpoint) else {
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
    let target: NativePageSession = requestedView == "plugins" ? plugins : home
    target.openRemoteView(url, store: connection.id, requestedView: requestedView)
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
      let connection = try saveRemoteConnection(name: preview.host, endpoint: preview.endpoint.absoluteString, webKey: preview.webKey, gatewayKey: "")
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
    plugins.preparePluginImport()
    isImportingLocalPlugin = true
    worker.async { [weak self] in
      let result = Self.importPluginCore(name: name, source: source)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isImportingLocalPlugin = false
        self.endBackgroundGraceIfLocalWorkIsComplete()
        switch result {
        case .success(let outcome):
          self.importedPlugin()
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
    plugins.preparePluginImport()
    isImportingLocalPlugin = true
    worker.async { [weak self] in
      let result = Self.importPluginBundleCore(archive: archive, isSource: isSource)
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isImportingLocalPlugin = false
        self.endBackgroundGraceIfLocalWorkIsComplete()
        switch result {
        case .success(let outcome):
          self.importedPlugin()
          self.notice = outcome.enabled
            ? "已启用：\(outcome.name)。若包含独立页面，请从左上角「页面插件」打开。"
            : "已导入：\(outcome.name)。保留原有停用状态，请在插件列表中启用。"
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
    home.begin(destination, message: "请在 Magpie 原版导入页面检查内容并确认保存。")
  }

  func cancelImport() {
    guard pendingImport != nil else { return }
    pendingImport = nil
    removePendingSharedInboxFile()
  }

  private var externalFromLocal: Bool = false

  func requestExternalURL(_ url: URL, fromLocal: Bool = false) {
    guard ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else {
      notice = "不支持此链接类型。"
      return
    }
    externalFromLocal = fromLocal
    pendingExternalURL = url
  }

  var canUseSystemLogin: Bool {
    guard externalFromLocal, localState == .running, let url = pendingExternalURL else { return false }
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
    openInSystemBrowser(url, fromLocalPage: externalFromLocal && localState == .running)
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
