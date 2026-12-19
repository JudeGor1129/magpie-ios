import UIKit
import WebKit

@MainActor
final class WebsiteUsageVisit: UIViewController, WKNavigationDelegate {
  private let account: WebsiteAccount
  private let browser: WKWebView
  private var revision: Int = 0
  private var problem: String?
  private var response: ((UsageReading?) -> Void)?
  private var reading: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private let hint = UILabel()

  init(_ account: WebsiteAccount, store: WKWebsiteDataStore) {
    self.account = account
    let config = WKWebViewConfiguration()
    config.websiteDataStore = store
    browser = WKWebView(frame: .zero, configuration: config)
    super.init(nibName: nil, bundle: nil)
    browser.navigationDelegate = self
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    navigationItem.title = "ChatGPT 官网"
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.end(nil) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(title: "核对用量", primaryAction: UIAction { [weak self] _ in self?.check() })
    let back = UIBarButtonItem(title: "返回用量页", primaryAction: UIAction { [weak self] _ in self?.load() })
    toolbarItems = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), back, UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)]
    navigationController?.setToolbarHidden(false, animated: false)
    hint.font = .preferredFont(forTextStyle: .footnote)
    hint.adjustsFontForContentSizeCategory = true
    hint.textColor = .secondaryLabel
    hint.numberOfLines = 0
    hint.text = "\(account.title)\n请在官网核实 \(account.localName) 和工作区，再点「核对用量」。"
    for item in [hint, browser] as [UIView] {
      item.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(item)
    }
    let guide = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      hint.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
      hint.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
      hint.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
      browser.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
      browser.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      browser.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      browser.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
    ])
  }

  private func load() {
    problem = nil
    browser.load(URLRequest(url: UsageReading.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 13))
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let url = navigationAction.request.url, url.scheme == "https", url.user == nil, url.port == nil, let host = url.host else { decisionHandler(.cancel); return }
    if navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
    let allowed = ["chatgpt.com", "auth.openai.com", "auth0.openai.com", "accounts.google.com", "appleid.apple.com", "account.apple.com", "login.microsoftonline.com", "login.live.com"]
    if !allowed.contains(host) || (response == nil && !UsageReading.official(url)) {
      problem = "WEB_LOGIN"
      decisionHandler(.cancel)
    } else { decisionHandler(.allow) }
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 400 {
      problem = http.statusCode == 429 ? "LIMIT" : http.statusCode >= 500 ? "OFFLINE" : "WEB_LOGIN"
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    revision += 1
    problem = nil
    if response != nil { navigationItem.title = "正在打开官网" }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if response != nil { navigationItem.title = browser.url?.host ?? "ChatGPT 官网" }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { problem = "OFFLINE" }

  private func failed(_ error: Error) {
    guard problem == nil, (error as NSError).code != NSURLErrorCancelled else { return }
    problem = (error as NSError).code == NSURLErrorTimedOut ? "TIMEOUT" : "OFFLINE"
  }

  private func capture() async -> UsageReading? {
    let before = revision
    guard problem == nil, !browser.isLoading, UsageReading.official(browser.url), !Task.isCancelled else { return nil }
    let value = try? await browser.magpieScript(UsageReading.script, arguments: ["expected": account.identity])
    guard !Task.isCancelled, before == revision, !browser.isLoading, UsageReading.official(browser.url),
          let string = value as? String, string.utf8.count <= 32768 else { return nil }
    return try? JSONDecoder().decode(UsageReading.self, from: Data(string.utf8))
  }

  func refresh() async -> (String, UsageReading?) {
    browser.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    load()
    defer { browser.stopLoading() }
    for _ in 0..<36 {
      try? await Task.sleep(nanoseconds: 400_000_000)
      if Task.isCancelled { return ("REMOVED",nil) }
      if let problem { return (problem,nil) }
      if let data = await capture() { return (data.conflict ? "MISMATCH" : "", data) }
    }
    return (browser.isLoading ? "TIMEOUT" : "WEB_LOGIN",nil)
  }

  func present(from presenter: UIViewController) async -> UsageReading? {
    await withCheckedContinuation { continuation in
      response = { value in continuation.resume(returning: value) }
      let navigation = UINavigationController(rootViewController: self)
      navigation.isModalInPresentation = true
      navigation.modalPresentationStyle = .pageSheet
      presenter.present(navigation, animated: true)
      load()
      expiry = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 265_000_000_000)
        if !Task.isCancelled { self?.end(nil) }
      }
    }
  }

  func end(_ value: UsageReading?) {
    expiry?.cancel()
    reading?.cancel()
    browser.stopLoading()
    guard let reply = response else { return }
    response = nil
    if let navigationController, navigationController.presentingViewController != nil {
      navigationController.dismiss(animated: true) { reply(value) }
    } else { reply(nil) }
  }

  private func check() {
    guard response != nil, reading == nil, presentedViewController == nil else { return }
    reading = Task { [weak self] in
      guard let self else { return }
      defer { reading = nil }
      let data = await capture()
      guard !Task.isCancelled, response != nil else { return }
      guard let data, data.projection != nil else {
        hint.text = data?.conflict == true ? "官网账号与所选绑定不符，未读取。" : "未识别到官网用量。请完成登录与验证，返回用量页后重试。"
        return
      }
      let version = revision
      let scope = data.workspace.isEmpty ? "请在官网检查当前工作区。" : "当前工作区：\(data.workspace)"
      let confirm = UIAlertController(title: "核对账号和工作区", message: "目标：\(account.localName)\n\(scope)\n只有你能确认官网正在展示所选供应商账号及同一工作区时才继续。无法确认请取消。", preferredStyle: .alert)
      confirm.addAction(UIAlertAction(title: "取消", style: .cancel))
      confirm.addAction(UIAlertAction(title: "已核对，两者一致", style: .default) { [weak self] _ in
        guard let self, self.revision == version, !self.browser.isLoading, UsageReading.official(self.browser.url) else { return }
        self.end(data)
      })
      present(confirm, animated: true)
    }
  }
}
