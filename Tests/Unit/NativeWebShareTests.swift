import WebKit
import XCTest
@testable import Magpie

final class NativeWebShareTests: XCTestCase {
  func testDisabledReplyWithoutInterfacesDecodes() throws {
    let data: Data = Data(#"{"enabled":false,"addresses":null}"#.utf8)
    let value: NativeWebShareInfo = try JSONDecoder().decode(NativeWebShareInfo.self, from: data)
    XCTAssertFalse(value.enabled)
    XCTAssertEqual(value.port, 3426)
    XCTAssertEqual(value.addresses, [])
    XCTAssertTrue(value.webKey.isEmpty)
  }

  @MainActor
  func testTemporaryKeyIsExcludedFromNormalStateAndClearedOnReset() async throws {
    let model: NativeWebShareModel = NativeWebShareModel()
    var reply: NativeWebShareInfo = NativeWebShareInfo()
    reply.enabled = true
    reply.webKey = UUID().uuidString
    reply.lanURL = "https://192.168.2.5:3426/"
    model.apply(reply, reveal: false)
    XCTAssertNil(model.revealedWebKey)
    model.apply(reply, reveal: true)
    XCTAssertEqual(model.revealedWebKey, reply.webKey)
    XCTAssertTrue(model.info.webKey.isEmpty)
    XCTAssertNil(URL(string: model.info.lanURL)?.query)
    model.hideKey()
    XCTAssertNil(model.revealedWebKey)
    XCTAssertTrue(model.info.enabled)
    model.apply(reply, reveal: true)
    model.reset()
    XCTAssertNil(model.revealedWebKey)
    XCTAssertEqual(model.info, NativeWebShareInfo())
    reply.enabled = false
    model.apply(reply, reveal: true)
    XCTAssertNil(model.revealedWebKey)
  }

  @MainActor
  func testHidingKeyDoesNotCancelPendingConfigurationCompletion() async {
    let model: NativeWebShareModel = NativeWebShareModel()
    let completed: XCTestExpectation = expectation(description: "配置回调已收回处理中状态")
    model.onConfigurationFinished = { completed.fulfill() }
    model.configure(host: "", port: "3426", enabled: false)
    XCTAssertTrue(model.isConfiguring)
    model.hideKey()
    await fulfillment(of: [completed], timeout: 15)
    XCTAssertFalse(model.isConfiguring)
    XCTAssertFalse(model.info.enabled)
    XCTAssertNil(model.revealedWebKey)
  }

  @MainActor
  func testEmbeddedHeaderControlsRemainCallableInWebKit() async throws {
    let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(WKUserScript(source: NativePageControls.shellScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    let ready: XCTestExpectation = expectation(description: "网页加载完成")
    let observer: TestNavigationObserver = TestNavigationObserver(ready: ready)
    web.navigationDelegate = observer
    let pages: String = NativePageCommand.allCases.filter(\.isPage).map { "<button data-view='\($0.rawValue)'></button>" }.joined()
    let html: String = """
    <!doctype html><body class="web window"><aside id="side"></aside><header class="top">
    <button id="sync"></button><button id="find"></button><button id="prefs"></button>
    <button id="navBack"></button><nav id="nav">\(pages)</nav></header>
    <main><div id="content" class="top">正文</div></main>
    <script>document.addEventListener('click', e => document.body.dataset.hit = e.target.id || e.target.dataset.view)</script></body>
    """
    web.loadHTMLString(html, baseURL: nil)
    await fulfillment(of: [ready], timeout: 20)
    withExtendedLifetime(observer) {}
    let hidden: Any? = try await web.evaluateJavaScript("['header.top', '#side'].every(s => getComputedStyle(document.querySelector(s)).display === 'none') && getComputedStyle(document.querySelector('#content')).display !== 'none'")
    XCTAssertEqual(hidden as? Bool, true)
    for command: NativePageCommand in NativePageCommand.allCases {
      let clicked: Any? = try await web.callAsyncJavaScript(NativePageControls.clickScript, arguments: ["selector": command.selector], in: nil, contentWorld: .defaultClient)
      XCTAssertEqual(clicked as? Bool, true, command.rawValue)
      let actual: Any? = try await web.evaluateJavaScript("document.body.dataset.hit")
      XCTAssertEqual(actual as? String, command.rawValue)
    }
  }
}

@MainActor
private final class TestNavigationObserver: NSObject, WKNavigationDelegate {
  let ready: XCTestExpectation

  init(ready: XCTestExpectation) {
    self.ready = ready
    super.init()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    ready.fulfill()
  }
}
