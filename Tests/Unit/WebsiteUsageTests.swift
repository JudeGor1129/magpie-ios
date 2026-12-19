import WebKit
import XCTest
@testable import Magpie

final class WebsiteUsageTests: XCTestCase {
  func testOfficialUsageTargetIsExact() {
    XCTAssertTrue(UsageReading.official(UsageReading.url))
    XCTAssertTrue(UsageReading.official(URL(string: "https://chatgpt.com/settings/usage/")))
    for raw in ["http://chatgpt.com/settings/usage", "https://chatgpt.com.evil.invalid/settings/usage", "https://chatgpt.com/settings/usage-old", "https://chatgpt.com:444/settings/usage", "https://chatgpt.com/settings/usage#login", "https://chatgpt.com/auth/login", "https://chatgpt.com/codex/settings/usage", "https://chatgpt.com/%73ettings/usage", "https://chatgpt.com/settings%2Fusage", "https://chatgpt.com/settings/usage%2F"] {
      XCTAssertFalse(UsageReading.official(URL(string:raw)))
    }
  }

  @MainActor
  func testRemoteOriginCannotUseLocalBindings() throws {
    let base = try XCTUnwrap(URL(string:"http://127.0.0.1:38222/"))
    XCTAssertTrue(WebsiteUsageBridge.local(base,base))
    for raw in ["http://localhost:38222/", "http://127.0.0.1:38221/", "http://127.0.0.1:38222/other", "https://127.0.0.1:38222/"] {
      XCTAssertFalse(WebsiteUsageBridge.local(URL(string:raw),base))
    }
  }

  func testWebsiteValuesDoNotExposeIdentity() throws {
    let account = WebsiteAccount(provider: "codex", id: "abc", label: "1", localName: "private@example.invalid")
    XCTAssertEqual(Set(account.projection.keys), ["provider","id","label"])
    let w = UsageReading.Window(label:"每周限额",used:0,resetAt:1900000000000)
    let data = UsageReading(windows:[w],credits:0,plan:"Pro",identity:"matched",workspace:"local",conflict:false,updatedAt:1800000000000)
    let snapshot = try XCTUnwrap(data.projection)
    XCTAssertEqual(Set(snapshot.keys), ["plan","updatedAt","windows","credits"])
    XCTAssertEqual(snapshot["credits"] as? Double,0)
    XCTAssertNil(UsageReading(windows:[],credits:nil,plan:nil,identity:"",workspace:"",conflict:false,updatedAt:1800000000000).projection)
    XCTAssertNil(UsageReading(windows:[w],credits:nil,plan:nil,identity:"",workspace:"",conflict:true,updatedAt:1800000000000).projection)
  }

  @MainActor
  func testReadVisibleWebsiteFixtureOnly() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame:CGRect(x:0,y:0,width:390,height:820), configuration:configuration)
    let html = """
    <main><h1>Usage</h1><div><h3>Weekly limit</h3><p>83% remaining</p><time datetime="2030-01-01T00:00:00Z">Resets tomorrow</time></div>
    <div hidden><h3>Daily limit</h3><p>99% used</p></div><div><h3>Credits remaining</h3><span>0</span></div>
    <section><h3>Other limit</h3><p>49%</p></section></main>
    """
    web.loadHTMLString(html, baseURL:UsageReading.url)
    for _ in 0..<200 {
      if !web.isLoading, web.url != nil { break }
      try await Task.sleep(nanoseconds: 30_000_000)
    }
    let value = try await web.magpieScript(UsageReading.script,arguments:["expected":"test@example.invalid"])
    let raw = try XCTUnwrap(value as? String)
    let data = try JSONDecoder().decode(UsageReading.self,from:Data(raw.utf8))
    XCTAssertEqual(data.windows.count,1)
    XCTAssertEqual(data.windows.first?.used,17)
    XCTAssertEqual(data.windows.first?.resetAt,1893456000000)
    XCTAssertEqual(data.credits,0)
  }
}
