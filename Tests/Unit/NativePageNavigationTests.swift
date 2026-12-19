import WebKit
import XCTest
@testable import Magpie

final class NativePageNavigationTests: XCTestCase {
  func testLocalMenuExcludesOnlyDesktopAgents() {
    let remote = NativePageCommand.pages(isRemote: true)
    let local = NativePageCommand.pages(isRemote: false)
    XCTAssertEqual(remote, [.agents, .sessions, .library, .artifacts, .providers, .routing, .groups, .gateway, .usage, .masking, .plugins])
    XCTAssertEqual(local, remote.filter { $0 != .agents })
    XCTAssertNil(NativePageCommand.displayedPage("agents", isRemote: false))
    XCTAssertEqual(NativePageCommand.displayedPage("agents", isRemote: true), .agents)
  }

  func testOnlyKnownRoutesCanSetATitle() {
    for page in NativePageCommand.pages(isRemote: true) {
      XCTAssertEqual(NativePageCommand.displayedPage(page.rawValue, isRemote: true), page)
      XCTAssertFalse(page.title.isEmpty)
    }
    XCTAssertEqual(NativePageCommand.displayedPage("settings", isRemote: false), .settings)
    for input in ["sync", "prefs", "find", "navBack", "providers?edit=1", "", "https://example.invalid/"] {
      XCTAssertNil(NativePageCommand.displayedPage(input, isRemote: true))
    }
  }

  @MainActor
  func testIsolatedPageProjectionTracksVisibleViewAndBack() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let scripts = configuration.userContentController
    let observer = PageObserver()
    scripts.add(observer, contentWorld: .defaultClient, name: NativePageControls.channel)
    scripts.add(observer, contentWorld: .defaultClient, name: NativePageControls.pluginPagesChannel)
    defer { scripts.removeScriptMessageHandler(forName: NativePageControls.pluginPagesChannel, contentWorld: .defaultClient) }
    scripts.addUserScript(WKUserScript(source: NativePageControls.navigationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    defer { scripts.removeScriptMessageHandler(forName: NativePageControls.channel, contentWorld: .defaultClient) }
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    let ready = expectation(description: "供应商页")
    observer.expect("providers", ready)
    let registered: XCTestExpectation = expectation(description: "插件菜单登记")
    observer.registered = registered
    web.loadHTMLString("""
    <!doctype html><body class="web window">
    <header><button id="navBack" hidden onclick="show('groups')"></button>
    <nav id="nav"><button data-view="plugin-fixture" data-plugin-page><span>Fixture</span></button><button data-view="routing" aria-current="page"></button>
    <button data-view="groups" onclick="show('groups')"></button></nav></header>
    <main class="view" id="view-providers"></main>
    <main class="view" id="view-groups" hidden><button id="internal" onclick="show('settings')"></button></main>
    <main class="view" id="view-settings" hidden></main>
    <main class="view" id="view-private-value" hidden></main>
    <script>
    document.body.dataset.bridge = typeof window.webkit?.messageHandlers?.magpieDisplayedPage
    function show(key) {
      for (const node of document.querySelectorAll('main')) node.hidden = node.id !== 'view-' + key
      document.getElementById('navBack').hidden = key !== 'settings'
    }
    </script></body>
    """, baseURL: nil)
    await fulfillment(of: [ready, registered], timeout: 90)
    XCTAssertEqual(observer.controls.pluginPages.map(\.key), ["plugin-fixture"])
    XCTAssertEqual(observer.controls.pluginPages.first?.title, "Fixture")
    let bridge = try await web.magpieScript("return document.body.dataset.bridge")
    XCTAssertEqual(bridge as? String, "undefined")
    for (selector, page) in [(NativePageCommand.groups.selector, "groups"), ("#internal", "settings"), ("#navBack", "groups")] {
      let changed = expectation(description: page)
      observer.expect(page, changed)
      let result = try await web.magpieScript(NativePageControls.clickScript, arguments: ["selector": selector])
      XCTAssertEqual(result as? Bool, true)
      await fulfillment(of: [changed], timeout: 5)
    }
    XCTAssertFalse(observer.controls.canGoBack)
    let hiddenBack = try await web.magpieScript(NativePageControls.clickScript, arguments: ["selector": "#navBack"])
    XCTAssertEqual(hiddenBack as? Bool, false)
    let unknown = expectation(description: "未知页面仅投影固定标记")
    observer.expect("other", unknown)
    _ = try await web.magpieScript("document.getElementById('view-groups').hidden = true; document.getElementById('view-private-value').hidden = false; return true")
    await fulfillment(of: [unknown], timeout: 5)
    XCTAssertEqual(observer.pages, ["providers", "groups", "settings", "groups", "other"])
  }
}

@MainActor
private final class PageObserver: NSObject, WKScriptMessageHandler {
  let controls: NativePageControls = NativePageControls()
  var registered: XCTestExpectation?
  private(set) var pages: [String] = []
  private var expected: String?
  private var waiting: XCTestExpectation?

  func expect(_ page: String, _ expectation: XCTestExpectation) {
    expected = page
    waiting = expectation
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    XCTAssertTrue(message.frameInfo.isMainFrame)
    guard let page = message.body as? String else { return XCTFail("页面标识必须是字符串") }
    if message.name == NativePageControls.pluginPagesChannel {
      controls.updatePluginPages(page)
      registered?.fulfill()
      registered = nil
      return
    }
    if page == "back-on" || page == "back-off" {
      controls.canGoBack = page == "back-on"
      return
    }
    if pages.last != page { pages.append(page) }
    if page == expected {
      waiting?.fulfill()
      waiting = nil
    }
  }
}
