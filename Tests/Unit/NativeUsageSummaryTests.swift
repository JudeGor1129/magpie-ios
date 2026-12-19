import Foundation
import WebKit
import XCTest
@testable import Magpie

final class NativeUsageSummaryTests: XCTestCase {
  private let empty: String = #"{"period":"today","calls":0,"errors":0,"input":0,"output":0,"cache_read":0,"cache_write":0,"models":[]}"#

  func testGatewaySummary() throws {
    let json: String = #"""
    {"period":"7d","since":"2026-11-01T00:00:00+08:00","bucket":"day",
     "calls":10,"errors":2,"retried":1,"input":80,"output":20,"cache_read":60,
     "cache_write":40,"cache_unknown":30,"reasoning":4,"series":[],"agents":[],
     "models":[{"name":"One","model":"a","calls":2,"sub":"omitted"},
               {"name":"One","model":"a","calls":3},{"model":"Two","calls":3},
               {"name":"B","calls":1},{"name":"A","calls":1}]}
    """#
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(json, for: .week)
    XCTAssertEqual([value.calls, value.errors, value.input, value.output, value.cacheRead, value.cacheWrite], [10, 2, 80, 20, 60, 40])
    XCTAssertEqual(value.hitRate, 0.4)
    XCTAssertEqual(value.ranking.map(\.name), ["One", "Two", "A"])
    XCTAssertEqual(value.ranking.map(\.calls), [5, 3, 1])
    XCTAssertFalse(value.isEmpty)
  }

  func testPeriodsAndEmpty() throws {
    XCTAssertEqual(NativeUsagePeriod.allCases.map(\.rawValue), ["today", "7d", "30d"])
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(empty, for: .today)
    XCTAssertTrue(value.isEmpty)
    XCTAssertNil(value.hitRate)
    XCTAssertTrue(value.ranking.isEmpty)
    XCTAssertThrowsError(try NativeUsageSnapshot.decode(empty, for: .month))
  }

  func testInvalidTotals() {
    for number: String in ["true", "null", "-1", "1.5", "9007199254740992", "\"0\""] {
      let json: String = empty.replacingOccurrences(of: "\"calls\":0", with: "\"calls\":\(number)")
      XCTAssertThrowsError(try NativeUsageSnapshot.decode(json, for: .today))
    }
    XCTAssertThrowsError(try NativeUsageSnapshot.decode("{}", for: .today))
  }

  func testInstanceBoundary() throws {
    let base: NativeUsageEndpoint = try XCTUnwrap(NativeUsageEndpoint(URL(string: "https://example.invalid:443/magpie/?view=usage#tab")))
    XCTAssertEqual(base.base, "https://example.invalid/magpie")
    XCTAssertNotEqual(base, NativeUsageEndpoint(URL(string: "https://example.invalid/other")))
    XCTAssertNotEqual(base, NativeUsageEndpoint(URL(string: "https://example.invalid:4430/magpie")))
    XCTAssertNil(NativeUsageEndpoint(URL(string: "file:///page")))
    let encoded = NativeUsageEndpoint(URL(string: "https://example.invalid/a%2Fb/%E4%B8%AD%20x/?view=usage#tab"))
    XCTAssertEqual(encoded?.base, "https://example.invalid/a%2Fb/%E4%B8%AD%20x")
    XCTAssertNotEqual(encoded, NativeUsageEndpoint(URL(string: "https://example.invalid/a/b/%E4%B8%AD%20x")))
    XCTAssertEqual(NativeUsageEndpoint(URL(string: "https://example.invalid/"))?.base, "https://example.invalid")
    XCTAssertNil(NativeUsageEndpoint(URL(string: "https://example.invalid/magpie//")))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testIsolatedSummaryRequestAndProjection() async throws {
    let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web: WKWebView = WKWebView(frame: .zero, configuration: configuration)
    let ready: XCTestExpectation = expectation(description: "加载本地用量页面")
    let observer: UsagePageObserver = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: nil)
    await fulfillment(of: [ready], timeout: 15)
    withExtendedLifetime(observer) {}
    let script: String = """
    const location = new URL('http://127.0.0.1:8080/demo/')
    const fetch = async (url, options) => {
      if (url !== location.href + 'api/usage?period=30d&tz=Asia%2FShanghai' ||
          options.mode !== 'same-origin' || options.redirect !== 'error' ||
          options.referrerPolicy !== 'no-referrer' || options.method !== 'GET') throw new Error()
      return {
        url, ok: true, redirected: false, headers: new Headers({'Content-Type':'application/json'}),
        json: async () => ({period, calls: 1, errors: 0, input: 3, output: 5, cache_read: 0, cache_write: 0,
          accounts: ['omitted'], sessions: ['omitted'], models: [{name: 'A', sub: 'omitted', calls: 1}]})
      }
    }
    \(NativeUsageEndpoint.script)
    """
    let arguments: [String: Any] = ["base": "http://127.0.0.1:8080/demo", "period": "30d", "zone": "Asia/Shanghai"]
    let raw: Any? = try await web.magpieScript(script, arguments: arguments)
    let json: String = try XCTUnwrap(raw as? String)
    XCTAssertFalse(json.contains("omitted"))
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(json, for: .month)
    XCTAssertEqual(value.ranking, [.init(name: "A", calls: 1)])
    XCTAssertEqual(value.input, 3)
  }
}

@MainActor
private final class UsagePageObserver: NSObject, WKNavigationDelegate {
  private let ready: XCTestExpectation

  init(_ ready: XCTestExpectation) {
    self.ready = ready
    super.init()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    ready.fulfill()
  }
}
