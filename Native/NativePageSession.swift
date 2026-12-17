import SwiftUI
import WebKit

@MainActor
final class NativePageSession: ObservableObject {
  weak var host: NativeHostModel?
  let isPlugin: Bool
  let controls: NativePageControls = NativePageControls()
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
  private var recoverOnShow: Bool = false
  private var pendingRefresh: Bool = false
  private var visible: Bool = false
  private var announced: Bool?
  private var preloader: Task<Void, Never>?

  init(plugins: Bool) {
    isPlugin = plugins
  }

  var pageIsRemote: Bool { pageDataStoreIdentifier != nil }
  var instanceLabel: String {
    guard let id = pageDataStoreIdentifier else { return "本机" }
    return host?.remoteConnections.first(where: { $0.id == id })?.name ?? "远程"
  }
  var currentPageStatus: String {
    pageIsRemote ? "远程 Magpie Web 管理界面" : host?.localState.title ?? "未连接"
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
    }
    if visible { evicted = false }
    pendingView = pending
    pageDataStoreIdentifier = store
    pageURL = url
    pageMessage = message
    pageIsLoading = url != nil
    documentID = nil
    pageReloadRevision += 1
    recoverOnShow = false
  }

  func openLocalView(_ view: String) {
    guard let host, host.localState == .running, let base = host.localURL else {
      host?.setNotice("请先启动本地 Magpie 服务。")
      return
    }
    if view == "plugins", isPlugin, !pageIsRemote, pageURL != nil, !pageMessage.contains("无法加载") { return }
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
    if !pageIsLoading { pageIsLoading = true }
    if documentID != nil { documentID = nil }
  }

  func pageDidFinish() {
    pageIsLoading = false
    pageMessage = pageIsRemote ? "远程 Magpie 页面已加载。" : "Magpie 页面已加载。"
    documentID = UUID()
    announced = nil
    host?.finished(self)
    if let view = pendingView { openWebView(view) }
    synchronize()
  }

  func pageDidFail(_ error: Error) {
    if (error as NSError).code == NSURLErrorCancelled { return }
    pageIsLoading = false
    pageMessage = "无法加载 Magpie 页面，请检查连接后重试。"
    host?.finishLocalPageWork()
  }

  func reloadPage() {
    guard pageURL != nil else { return }
    recoverOnShow = false
    pageDidStart()
    pageReloadRevision += 1
  }

  func recoverTerminatedPage() {
    if canPresent { reloadPage() } else { recoverOnShow = true }
  }

  func cache(_ web: WKWebView) {
    retained = web
    controls.webView = web
  }

  func discard() {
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
    recoverOnShow = false
    pageIsLoading = false
  }

  func setVisible(_ value: Bool) {
    visible = value
    if value {
      host?.applyPageTheme(theme)
      if evicted {
        evicted = false
        if pageURL != nil { pageDidStart() }
      }
      if !isPlugin, documentID != nil { host?.plugins.schedulePreload() }
    }
    synchronize()
  }

  func refreshData() {
    pendingRefresh = true
    synchronize()
  }

  func synchronize() {
    if recoverOnShow && canPresent { reloadPage(); return }
    guard let web = retained, documentID != nil, !pageIsLoading else { return }
    let show: Bool = canPresent
    if show != announced {
      announced = show
      web.evaluateJavaScript(show ? "window.magpieWindowVisibility?.(true);void 0" : "window.magpieWindowVisibility?.(false);void 0", completionHandler: nil)
    }
    if show, pendingRefresh, !web.isLoading, let host {
      pendingRefresh = false
      controls.perform(.refresh, model: host)
    }
  }

  func schedulePreload() {
    guard isPlugin, retained == nil, !pageIsRemote, pageURL == nil, preloader == nil else { return }
    preloader = Task(priority: .utility) { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 650_000_000)
      guard let self, !Task.isCancelled else { return }
      self.preloader = nil
      guard let host, host.home.canPresent, host.home.documentID != nil, !host.home.pageIsLoading,
            host.localState == .running, host.localWebSessionReady, self.pageURL == nil,
            self.retained == nil, !self.visible, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
      self.openLocalView("plugins")
      NativeMagpieWebView.preload(host, session: self)
    }
  }
}
