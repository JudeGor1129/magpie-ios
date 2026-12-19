import SafariServices
import WebKit

@MainActor
final class WebsiteUsageBridge: NSObject, WKScriptMessageHandlerWithReply {
  static let channel = "magpieWebsiteUsage"
  private weak var session: NativePageSession?
  private var stores: [String: WKWebsiteDataStore] = [:]
  private var confirmed: [String: String] = [:]
  private var last: (String, UsageReading)?
  private var visit: WebsiteUsageVisit?
  private var pending: Task<(String, UsageReading?), Never>?
  private var pendingID: String?
  private var revision = UUID()
  private var allowed = false
  private weak var alert: UIAlertController?
  private var approvedPage: String?
  private let deniedKey = "mg.usage.deny.23dac0bdca240fe4b52f76203bf8ba45"

  init(session: NativePageSession) {
    self.session = session
  }

  func invalidate(revoke: Bool = false) {
    revision = UUID()
    pending?.cancel()
    pending = nil
    pendingID = nil
    visit?.end(nil)
    visit = nil
    last = nil
    alert?.dismiss(animated: false)
    alert = nil
    if revoke {
      allowed = false
      approvedPage = nil
      stores.removeAll()
      confirmed.removeAll()
    }
  }

  func permissionMenu() {
    guard let session, session.canPresent, session.controls.catalogStatus != .unavailable, !session.pageIsRemote, approvedPage != nil,
          let root = session.retained?.window?.rootViewController, root.presentedViewController == nil else { return }
    let menu = UIAlertController(title: "ChatGPT 用量 1.1.0", message: "允许此原版插件在前台列出本机已启用的 ChatGPT 和 ChatGPT API 登录，并在你核对官网账号及工作区后读取额度。不会提供登录凭据。撤销将关闭本页的独立官网会话。", preferredStyle: .alert)
    let page = approvedPage
    menu.addAction(UIAlertAction(title: "不允许", style: .destructive) { [weak self] _ in
      guard let self else { return }
      UserDefaults.standard.set(true, forKey: self.deniedKey)
      self.invalidate(revoke: true)
      self.session?.host?.home.usageBridge.invalidate(revoke: true)
      self.session?.host?.plugins.usageBridge.invalidate(revoke: true)
      self.notify(false)
    })
    if !allowed {
      menu.addAction(UIAlertAction(title: "本次允许", style: .default) { [weak self] _ in
        guard let self, let page, self.approvedPage == page, self.session?.canPresent == true else { return }
        UserDefaults.standard.removeObject(forKey: self.deniedKey)
        self.allowed = true
        self.notify(true)
      })
    }
    menu.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
      guard let self, !self.allowed else { return }
      UserDefaults.standard.set(true, forKey: self.deniedKey)
    })
    alert = menu
    root.present(menu, animated: true)
  }

  private func notify(_ value: Bool) {
    session?.retained?.evaluateJavaScript(value ? "window.magpieUsagePermission?.(true);void 0" : "window.magpieUsagePermission?.(false);void 0", completionHandler: nil)
  }

  private func active(_ view: WKWebView, page: String, ticket: UUID) async -> Bool {
    guard let session, session.canPresent, session.host?.sceneIsActive == true,
          !session.pageIsRemote, session.controls.catalogStatus != .unavailable, session.owns(view), view.window != nil,
          let host = session.host, host.localState == .running, let base = host.localURL,
          Self.local(view.url, base), ticket == revision else { return false }
    let source = """
      if (document.hidden || !document.body?.matches('body.web.window')) return false
      const frames = [...document.querySelectorAll('main.plugin-page:not([hidden]) > iframe.plugin-frame')]
      return frames.length === 1 && frames[0].sandbox.length === 1 && frames[0].sandbox.contains('allow-scripts') && frames[0].getClientRects().length > 0 && new URL(frames[0].src).origin === location.origin && new URL(frames[0].src).pathname === path
      """
    let result = try? await view.magpieScript(source, arguments: ["path": page])
    return result as? Bool == true && ticket == revision && session.canPresent && session.owns(view) && Self.local(view.url, base)
  }

  static func local(_ url: URL?, _ base: URL) -> Bool {
    guard let url, base.host == "127.0.0.1", base.port != nil, url.host == base.host, url.port == base.port, url.user == nil else { return false }
    return url.scheme == "http" && url.scheme == base.scheme && url.path == "/"
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
    let denied: [String: Any] = ["v":2,"error":"DENIED","accounts":[String]()]
    guard message.name == Self.channel, message.frameInfo.isMainFrame, let view = message.webView,
          let session, !session.pageIsRemote, session.owns(view), let base = session.host?.localURL,
          Self.local(message.frameInfo.request.url, base), Self.local(view.url, base),
          let body = message.body as? [String: Any], let page = body["page"] as? String,
          page.utf8.count < 128, !page.contains("\0"), let request = body["request"] as? [String: Any],
          request["v"] as? Int == 2, let op = request["op"] as? String else { replyHandler(denied, nil); return }
    if op == "hide" { invalidate(revoke: true); replyHandler(["ok":true],nil); return }
    let ticket = revision
    Task { @MainActor [weak self] in
      guard let self, await self.active(view, page: page, ticket: ticket),
            await WebsiteAccount.load(page, list: false) != nil,
            await self.active(view, page: page, ticket: ticket) else { replyHandler(["error":"DENIED"],nil); return }
      self.approvedPage = page
      if op == "supports" { replyHandler(["v":2],nil); return }
      if op == "site", let presenter = view.window?.rootViewController, presenter.presentedViewController == nil {
        presenter.present(SFSafariViewController(url: UsageReading.url), animated: true)
        replyHandler(["ok":true],nil)
        return
      }
      guard self.allowed && !UserDefaults.standard.bool(forKey: self.deniedKey) else {
        if op == "list" && !UserDefaults.standard.bool(forKey: self.deniedKey) && self.alert == nil { self.permissionMenu() }
        replyHandler(denied,nil)
        return
      }
      guard let accounts = await WebsiteAccount.load(page, list: true), await self.active(view, page: page, ticket: ticket), self.allowed else { replyHandler(denied,nil); return }
      let valid = Set(accounts.map(\.id))
      self.stores = self.stores.filter { valid.contains($0.key) }
      self.confirmed = self.confirmed.filter { valid.contains($0.key) }
      if let cached = self.last, !valid.contains(cached.0) { self.last = nil }
      if op == "list" {
        replyHandler(["v":2,"accounts":accounts.map(\.projection)] as [String:Any],nil)
        return
      }
      guard op == "open" || op == "read", let account = accounts.first(where: { $0.provider == request["provider"] as? String && $0.id == request["account"] as? String }) else {
        replyHandler(["v":2,"error":"REMOVED"] as [String:Any],nil)
        return
      }
      let result = await self.query(account, open: op == "open", refresh: request["refresh"] as? Bool == true, view: view, ticket: ticket)
      guard await self.active(view, page: page, ticket: ticket), self.allowed,
            let after = await WebsiteAccount.load(page, list: true), after.contains(account),
            await self.active(view, page: page, ticket: ticket) else {
        self.stores[account.id] = nil
        self.confirmed[account.id] = nil
        if self.last?.0 == account.id { self.last = nil }
        replyHandler(["v":2,"error":"REMOVED"] as [String:Any],nil)
        return
      }
      replyHandler(result,nil)
    }
  }

  private func query(_ account: WebsiteAccount, open: Bool, refresh: Bool, view: WKWebView, ticket: UUID) async -> [String: Any] {
    func error(_ code: String) -> [String: Any] { ["v":2,"error":code] }
    func answer(_ reading: UsageReading) -> [String: Any] {
      guard let snapshot = reading.projection else { return error("EMPTY") }
      return ["v":2,"provider":account.provider,"account":account.id,"source":UsageReading.url.absoluteString,"verified":true,"snapshot":snapshot]
    }
    let id = account.id
    if open {
      guard visit == nil, let presenter = view.window?.rootViewController, presenter.presentedViewController == nil else { return ["ok":false] }
      pending?.cancel()
      pending = nil
      pendingID = nil
      last = nil
      let store = stores[id] ?? WKWebsiteDataStore.nonPersistent()
      let browser = WebsiteUsageVisit(account, store: store)
      visit = browser
      let result = await browser.present(from: presenter)
      guard visit === browser else { return ["ok":false] }
      visit = nil
      guard ticket == revision, let data = result, data.projection != nil else {
        stores[id] = nil
        confirmed[id] = nil
        return ["ok":false]
      }
      if stores.count >= 6 && stores[id] == nil, let oldest = stores.keys.sorted().first {
        stores[oldest] = nil
        confirmed[oldest] = nil
      }
      stores[id] = store
      confirmed[id] = data.identity == "matched" && !data.workspace.isEmpty ? data.workspace : nil
      last = (id,data)
      return ["ok":true]
    }
    guard visit == nil else { return error("WEB_LOGIN") }
    if let (key,data) = last, key == id {
      let age = Int64(Date().timeIntervalSince1970 * 1000) - data.updatedAt
      if age >= 0 && age < (refresh ? 12000 : 45000) { return answer(data) }
    }
    guard let store = stores[id] else { return error("WEB_LOGIN") }
    guard let workspace = confirmed[id] else { return error("MISMATCH") }
    let task: Task<(String, UsageReading?), Never>
    if pendingID == id, let current = pending { task = current }
    else {
      pending?.cancel()
      task = Task { await WebsiteUsageVisit(account, store: store).refresh() }
      pending = task
      pendingID = id
    }
    let (status, data) = await task.value
    guard !task.isCancelled, ticket == revision else { return error("REMOVED") }
    if pendingID == id { pendingID = nil; pending = nil }
    if !status.isEmpty {
      if ["WEB_LOGIN","MISMATCH"].contains(status) { last = nil; confirmed[id] = nil; stores[id] = nil }
      return error(status)
    }
    guard let data, data.identity == "matched", data.workspace == workspace, !data.conflict else {
      last = nil
      confirmed[id] = nil
      return error("MISMATCH")
    }
    last = (id,data)
    return answer(data)
  }
}
