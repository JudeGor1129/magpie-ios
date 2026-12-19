import Darwin
import SwiftUI
import WebKit

// Monotonic and sleep-inclusive, matching ContinuousClock on the iOS 15 path.
private enum NativeRecoveryClock {
  private static let secondsPerTick: Double = {
    var scale = mach_timebase_info_data_t()
    mach_timebase_info(&scale)
    return Double(scale.numer) / Double(scale.denom) / 1_000_000_000
  }()

  static var now: TimeInterval { Double(mach_continuous_time()) * secondsPerTick }
}

enum NativePageFailure: Equatable {
  case terminated, stalled, network, unresponsive, unauthorized, other

  static func lostDocument(_ error: Error) -> Bool {
    guard let failure = error as? WKError else { return false }
    return failure.code == .webContentProcessTerminated || failure.code == .webViewInvalidated
  }

  static func response(status: Int, localRoot: Bool) -> Self? {
    if status == 401 { return localRoot ? .unauthorized : nil }
    if status == 408 || (500...599).contains(status) { return .network }
    return nil
  }
}

struct NativePageRecovery {
  enum Action: Equatable { case none, rebuild, probe }
  private(set) var failure: NativePageFailure?
  private var attempted = false
  private var finished: TimeInterval?

  mutating func fail(_ cause: NativePageFailure, at time: TimeInterval? = nil) {
    if let finished, (time ?? NativeRecoveryClock.now) - finished >= 30 { attempted = false }
    finished = nil
    failure = cause
  }

  mutating func finish(at time: TimeInterval? = nil) {
    failure = nil
    finished = time ?? NativeRecoveryClock.now
  }

  mutating func retry(automatic: Bool) {
    attempted = automatic
    failure = nil
    finished = nil
  }

  func action(active: Bool, local: Bool, resuming: Bool) -> Action {
    guard active, !attempted, let failure else { return .none }
    switch failure {
    case .terminated, .stalled: return .rebuild
    case .unauthorized: return local ? .rebuild : .none
    case .network: return local ? .probe : (resuming ? .rebuild : .none)
    case .unresponsive: return local && resuming ? .probe : .none
    case .other: return .none
    }
  }
}

@MainActor
final class NativePageSession: ObservableObject {
  weak var host: NativeHostModel?
  let isPlugin: Bool
  @Published private(set) var pluginDestination: NativePluginDestination = .local
  private(set) var shouldShowImportedPlugin: Bool = false
  let controls: NativePageControls = NativePageControls()
  lazy var usageBridge = WebsiteUsageBridge(session: self)
  private(set) var retained: WKWebView?
  @Published private(set) var pageURL: URL?
  @Published private(set) var pageDataStoreIdentifier: UUID?
  @Published private(set) var pageIsLoading: Bool = false
  @Published private(set) var pageMessage: String = "正在启动本地 Magpie 服务。"
  @Published private(set) var pageReloadRevision: Int = 0
  @Published private(set) var documentID: UUID?
  @Published private(set) var generation: UUID = UUID()
  private(set) var theme: NativePageTheme = .system
  private var pendingView: String?
  private var recovery = NativePageRecovery()
  private var previousDocument: UUID?
  private var deadline: Task<Void, Never>?
  private var probe: Task<Void, Never>?
  var hasPageFailure: Bool { recovery.failure != nil && !pageIsLoading }
  private var recoveryAllowed: Bool { canPresent && host?.sceneIsActive == true && !evicted }
  private var pendingRefresh: Bool = false
  private var catalogDirty = false
  private var catalogRevision = 0
  private var tabVisible: Bool = false
  private var visible: Bool = false
  private var announced: Bool?
  private var preloader: Task<Void, Never>?

  private let stores: NativePageDataStores

  init(plugins: Bool, stores: NativePageDataStores? = nil) {
    isPlugin = plugins
    self.stores = stores ?? NativePageDataStores()
  }

  var websiteDataStore: WKWebsiteDataStore {
    stores.store(for: pageDataStoreIdentifier)
  }

  func owns(_ web: WKWebView) -> Bool {
    retained === web && controls.webView === web && stores.owns(web.configuration.websiteDataStore, for: pageDataStoreIdentifier)
  }

  var pageIsRemote: Bool { pageDataStoreIdentifier != nil }
  var instanceLabel: String {
    guard let id = pageDataStoreIdentifier else { return "本机" }
    return host?.remoteConnections.first(where: { $0.id == id })?.name ?? "远程"
  }
  var currentPageStatus: String {
    if !pageIsRemote, recovery.failure == .unresponsive { return "本机网页服务未响应" }
    return pageIsRemote ? "远程 Magpie Web 管理界面" : host?.localState.title ?? "未连接"
  }
  var canPresent: Bool { visible && host?.appActivity == .foreground }

  func applyPageTheme(_ value: NativePageTheme) {
    theme = value
    if visible { host?.applyPageTheme(value) }
  }

  func begin(_ url: URL?, store: UUID? = nil, pending: String? = nil, message: String) {
    if store != pageDataStoreIdentifier || url == nil {
      discard()
      applyPageTheme(.system)
      pendingRefresh = false
      catalogDirty = false
      catalogRevision += 1
    }
    pauseRecovery()
    recovery = NativePageRecovery()
    previousDocument = nil
    if visible { evicted = false }
    pendingView = pending
    pageDataStoreIdentifier = store
    pageURL = url
    pageMessage = message
    pageIsLoading = url != nil
    documentID = nil
    pageReloadRevision += 1
    armDeadline()
  }

  var showsWeb: Bool {
    guard isPlugin else { return true }
    switch pluginDestination {
    case .local: return !pageIsRemote
    case .remoteList: return false
    case .remotePage: return pageIsRemote
    }
  }

  func preparePluginImport() {
    shouldShowImportedPlugin = isPlugin && pluginDestination == .local
  }

  func selectPluginMode(_ mode: PluginMode) {
    guard isPlugin else { return }
    shouldShowImportedPlugin = false
    pluginDestination = mode == .local ? .local : .remoteList
    if mode == .local, let host {
      switch host.localState {
      case .running:
        openLocalView("plugins")
      case .stopped:
        host.startLocal()
      case .starting:
        break
      case .stopping:
        host.setNotice("本机服务正在停止，请稍后再切换到本机模式。")
      case .failed:
        host.setNotice("本机核心启动失败。请退出并重新打开 App 后再试。")
      }
    }
    updateVisibility()
  }

  func openRemoteView(_ url: URL, store: UUID, requestedView: String?) {
    begin(url, store: store, pending: requestedView, message: "正在打开远程 Magpie。Web 管理密钥只会发送到此实例的来源。")
    if isPlugin {
      shouldShowImportedPlugin = false
      pluginDestination = .remotePage
      updateVisibility()
    }
  }

  func closeRemoteView(message: String) {
    if isPlugin, pluginDestination == .remotePage { selectPluginMode(.remote) }
    begin(nil, message: message)
    if !isPlugin, host?.localState == .running { openLocalView("providers") }
  }

  private func openLocalPluginsIfNeeded() {
    guard isPlugin, tabVisible, pluginDestination == .local, host?.localState == .running,
          pageURL == nil || pageIsRemote else { return }
    openLocalView("plugins")
  }

  func openLocalSync() -> Bool {
    guard !isPlugin, let host, host.localState == .running, let base: URL = host.localURL,
          let url: URL = NativeLocalWeb.syncURL(base: base, ready: host.localWebSessionReady) else {
      host?.setNotice("请先启动本地 Magpie 服务。")
      return false
    }
    begin(url, message: "正在打开本机同步与备份。")
    return true
  }

  func openLocalView(_ view: String) {
    guard !isPlugin || pluginDestination == .local else { return }
    guard let host, host.localState == .running, let base = host.localURL else {
      host?.setNotice("请先启动本地 Magpie 服务。")
      return
    }
    if view == "plugins", isPlugin, !pageIsRemote, pageURL != nil, !hasPageFailure { return }
    if host.localWebSessionReady, let url = destination(base, view: view) {
      begin(url, message: "正在加载本地 Magpie 页面。")
    } else {
      begin(base, pending: view, message: "正在加载本地 Magpie 页面。")
    }
  }

  private func destination(_ base: URL, view: String) -> URL? {
    guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
    parts.queryItems = [URLQueryItem(name: "view", value: view), URLQueryItem(name: "locale", value: "zh")]
    return parts.url
  }

  func openWebView(_ view: String) {
    guard NativePageCommand(rawValue: view)?.isPage == true else { return }
    guard let base = pageURL, !pageIsLoading else { pendingView = view; return }
    pendingView = nil
    guard let url = destination(base, view: view), url != base else { return }
    begin(url, store: pageDataStoreIdentifier, message: "正在打开 Magpie 页面。")
  }

  func pageDidStart() {
    usageBridge.invalidate()
    if let documentID { previousDocument = documentID; self.documentID = nil }
    if !pageIsLoading { pageIsLoading = true }
    armDeadline()
  }

  func pageDidFinish() {
    pauseRecovery()
    recovery.finish()
    previousDocument = nil
    pageIsLoading = false
    pageMessage = pageIsRemote ? "远程 Magpie 页面已加载。" : "Magpie 页面已加载。"
    documentID = UUID()
    announced = nil
    host?.finished(self)
    if let view = pendingView { openWebView(view) }
    synchronize()
  }

  func pageDidFail(_ error: Error, provisional: Bool = false) {
    let failure = error as NSError
    if failure.domain == NSURLErrorDomain {
      switch failure.code {
      case NSURLErrorCancelled:
        if provisional, let previousDocument {
          pauseRecovery()
          self.previousDocument = nil
          documentID = previousDocument
          pageIsLoading = false
          host?.finishLocalPageWork()
          synchronize()
          return
        }
        fail(.network)
      case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
           NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost:
        fail(.network)
      default: fail(.other)
      }
    } else if NativePageFailure.lostDocument(error) {
      recoverTerminatedPage()
    } else {
      fail(.other)
    }
  }

  func fail(_ cause: NativePageFailure) {
    guard pageURL != nil, !evicted else { return }
    pauseRecovery()
    if documentID != nil, let current = controls.current, current.isPage, let base = pageURL {
      pageURL = destination(base, view: current.rawValue) ?? base
    }
    recovery.fail(cause)
    previousDocument = nil
    documentID = nil
    announced = nil
    pageIsLoading = false
    pageMessage = "无法加载 Magpie 页面，请检查连接后重试。"
    if cause == .stalled { retained?.stopLoading() }
    if cause == .unauthorized, !pageIsRemote { host?.localSessionExpired() }
    host?.finishLocalPageWork()
    synchronize()
  }

  func reloadPage() {
    retry(automatic: false)
  }

  private func retry(automatic: Bool) {
    guard let target = pageURL else { return }
    if recovery.failure == .unauthorized, !pageIsRemote {
      guard let host, host.localState == .running, let base = host.localURL,
            let url = NativeLocalWeb.authenticatedURL(base: base, target: target) else { return }
      pageURL = url
    }
    pauseRecovery()
    if recovery.failure != nil { discard() }
    recovery.retry(automatic: automatic)
    pageDidStart()
    pageReloadRevision += 1
  }

  func recoverTerminatedPage() {
    fail(.terminated)
  }

  func pauseRecovery() {
    deadline?.cancel()
    deadline = nil
    probe?.cancel()
    probe = nil
  }

  private func armDeadline(resuming: Bool = false) {
    guard deadline == nil, recoveryAllowed, pageURL != nil, pageIsLoading else { return }
    let checkInterruptedLoad = resuming && retained?.isLoading == false
    deadline = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: checkInterruptedLoad ? 1_000_000_000 : 50_000_000_000)
      guard !Task.isCancelled, let self, self.pageIsLoading, self.recoveryAllowed else { return }
      if checkInterruptedLoad, self.retained?.isLoading != false {
        self.deadline = nil
        self.armDeadline()
        return
      }
      self.fail(.stalled)
    }
  }

  private func checkLocalWeb() {
    guard probe == nil, let host, host.localState == .running,
          let base = host.localURL, let target = pageURL, NativeLocalWeb.matches(base: base, target: target) else { return }
    probe = Task { @MainActor [weak self, weak host] in
      let responding = await NativeLocalWeb.responds(base)
      guard !Task.isCancelled, let self, let host else { return }
      self.probe = nil
      guard self.recoveryAllowed, !self.pageIsRemote, self.pageURL == target,
            host.localState == .running, host.localURL == base,
            self.recovery.action(active: true, local: true, resuming: true) == .probe else { return }
      if responding {
        self.retry(automatic: true)
      } else {
        self.recovery.fail(.unresponsive)
        self.pageMessage = "无法加载 Magpie 页面，本机网页服务未响应，请稍后重试。"
      }
    }
  }

  func cache(_ web: WKWebView) {
    guard stores.owns(web.configuration.websiteDataStore, for: pageDataStoreIdentifier) else { return }
    retained = web
    controls.webView = web
  }

  func discard() {
    usageBridge.invalidate(revoke: true)
    pauseRecovery()
    previousDocument = nil
    preloader?.cancel()
    preloader = nil
    guard let web = retained else { return }
    retained = nil
    controls.webView = nil
    controls.reset()
    web.stopLoading()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    let scripts: WKUserContentController = web.configuration.userContentController
    scripts.removeScriptMessageHandler(forName: WebsiteUsageBridge.channel, contentWorld: .page)
    scripts.removeScriptMessageHandler(forName: NativePageControls.catalogChannel, contentWorld: .page)
    scripts.removeScriptMessageHandler(forName: NativePageTheme.channel, contentWorld: .defaultClient)
    scripts.removeScriptMessageHandler(forName: NativePageControls.channel, contentWorld: .defaultClient)
    scripts.removeScriptMessageHandler(forName: NativePageControls.pluginPagesChannel, contentWorld: .defaultClient)
    generation = UUID()
    documentID = nil
    announced = nil
  }

  @Published private(set) var evicted: Bool = false

  func evict() {
    guard !visible else { return }
    preloader?.cancel()
    preloader = nil
    guard retained != nil else { return }
    if let current = controls.current, current.isPage, let base = pageURL, documentID != nil {
      pageURL = destination(base, view: current.rawValue) ?? base
    }
    evicted = true
    discard()
    recovery = NativePageRecovery()
    pageIsLoading = false
  }

  func setVisible(_ value: Bool) {
    shouldShowImportedPlugin = false
    tabVisible = value
    openLocalPluginsIfNeeded()
    updateVisibility()
  }

  private func updateVisibility() {
    let value: Bool = tabVisible && showsWeb
    let resumed: Bool = value && !visible
    visible = value
    if value {
      host?.applyPageTheme(theme)
      if evicted {
        evicted = false
        if pageURL != nil { pageDidStart() }
      }
      if !isPlugin, documentID != nil { host?.plugins.schedulePreload() }
    }
    synchronize(resuming: resumed)
  }

  func refreshPluginPages(manual: Bool = false) {
    catalogDirty = true
    guard canPresent, let web = retained, let documentID, !pageIsLoading, !web.isLoading,
          let page = web.url, let target = pageURL, page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      if manual { host?.setNotice("页面仍在加载，请稍后重试。") }
      return
    }
    catalogRevision += 1
    let revision = catalogRevision
    catalogDirty = false
    MagpieRefreshCatalog(web, Self.catalogScript, ["remote":pageIsRemote]) { [weak self, weak web] result, error in
      guard let self, let web, self.retained === web, self.documentID == documentID, self.catalogRevision == revision else { return }
      if error == nil, result as? Int == -2 {
        if self.canPresent && manual { self.host?.setNotice("部分插件读取失败，已显示可用的页面。请检查安装状态后重试。") }
        return
      }
      guard error == nil, let count = result as? Int, count >= 0 else {
        if self.canPresent && manual { self.host?.setNotice("页面插件目录未能读取，请重试。已保留现有入口。") }
        return
      }
      if self.canPresent && manual {
        self.host?.setNotice(count > 0 ? "已找到 \(count) 个页面插件，请从左上角菜单打开。" : "当前实例没有启用的页面插件。请在插件列表中检查安装和启用状态。")
      }
    }
  }

  static let catalogScript = """
  const load = window.loadPluginPages
  if (typeof load !== 'function') return -1
  let timer
  try {
    const timeout = new Promise(resolve => { timer = setTimeout(() => resolve(false), 12000) })
    if (await Promise.race([load(), timeout]) === false) return -1
    if (!remote) return window.magpieCatalogSize?.() ?? -1
    const nav = document.querySelector('#nav')
    if (!nav) return -1
    window.dispatchEvent(new Event('magpie-plugin-index'))
    return nav.querySelectorAll('button[data-plugin-page]').length
  } finally { clearTimeout(timer) }
  """

  func refreshData() {
    catalogDirty = true
    pendingRefresh = true
    synchronize()
  }

  func synchronize(resuming: Bool = false) {
    if !recoveryAllowed { pauseRecovery() }
    switch recovery.action(active: recoveryAllowed && !pageIsLoading, local: !pageIsRemote, resuming: resuming) {
    case .rebuild: retry(automatic: true); return
    case .probe: checkLocalWeb(); return
    case .none: break
    }
    armDeadline(resuming: resuming)
    guard let web = retained, let documentID, !pageIsLoading else { return }
    if resuming, recoveryAllowed, web.url == nil, !web.isLoading {
      recoverTerminatedPage()
      return
    }
    let show: Bool = canPresent
    if show != announced {
      announced = show
      if !show { usageBridge.invalidate() }
      web.evaluateJavaScript(show ? "window.magpieUsageVisibility?.(true);window.magpieWindowVisibility?.(true);void 0" : "window.magpieUsageVisibility?.(false);window.magpieWindowVisibility?.(false);void 0") { [weak self, weak web] _, error in
        guard let self, let web, self.retained === web, self.documentID == documentID,
              self.announced == show, let error else { return }
        self.announced = nil
        if NativePageFailure.lostDocument(error) {
          self.recoverTerminatedPage()
        }
      }
    }
    if show, catalogDirty, !web.isLoading { refreshPluginPages() }
    if show, pendingRefresh, !web.isLoading, let host {
      pendingRefresh = false
      controls.perform(.refresh, model: host)
    }
  }

  func schedulePreload() {
    guard isPlugin, pluginDestination == .local, retained == nil, !pageIsRemote, pageURL == nil, preloader == nil else { return }
    preloader = Task(priority: .utility) { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 650_000_000)
      guard let self, !Task.isCancelled else { return }
      self.preloader = nil
      guard let host, host.home.canPresent, host.home.documentID != nil, !host.home.pageIsLoading,
            host.localState == .running, host.localWebSessionReady, self.pageURL == nil,
            self.pluginDestination == .local, self.retained == nil, !self.tabVisible, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
      self.openLocalView("plugins")
      NativeMagpieWebView.preload(host, session: self)
    }
  }
}
