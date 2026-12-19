import XCTest
@testable import Magpie

final class NativeRecoveryTests: XCTestCase {
  func testLocalSyncDestinationUsesOnlyLocalSettings() throws {
    let base: URL = try XCTUnwrap(URL(string: "http://127.0.0.1:5555/?view=providers&k=fixture&tab=other#ignored"))
    let ready: URL = try XCTUnwrap(NativeLocalWeb.syncURL(base: base, ready: true))
    XCTAssertEqual(ready.absoluteString, "http://127.0.0.1:5555/?view=settings&tab=sync&locale=zh")
    XCTAssertEqual(NativeLocalWeb.syncURL(base: base, ready: false), NativeLocalWeb.authenticatedURL(base: base, target: ready))
    XCTAssertNil(NativeLocalWeb.syncURL(base: ready, ready: false))
    for raw: String in ["https://example.invalid/", "http://localhost:5555/admin", "http://example.invalid:5555/"] {
      let invalid: URL = try XCTUnwrap(URL(string: raw))
      XCTAssertNil(NativeLocalWeb.syncURL(base: invalid, ready: true))
      XCTAssertNil(NativeLocalWeb.syncURL(base: invalid, ready: false))
    }
  }

  @MainActor
  func testCancelledFirstLoadUnlocksRetryWithoutChangingInstance() throws {
    let page = NativePageSession(plugins: false)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/?view=providers"))
    let store = UUID()
    page.begin(url, store: store, message: "正在加载")
    let revision = page.pageReloadRevision
    page.pageDidFail(URLError(.cancelled), provisional: true)
    XCTAssertFalse(page.pageIsLoading)
    XCTAssertTrue(page.hasPageFailure)
    XCTAssertNil(page.documentID)
    page.reloadPage()
    XCTAssertTrue(page.pageIsLoading)
    XCTAssertFalse(page.hasPageFailure)
    XCTAssertEqual(page.pageReloadRevision, revision + 1)
    XCTAssertEqual(page.pageURL, url)
    XCTAssertEqual(page.pageDataStoreIdentifier, store)
  }

  @MainActor
  func testOnlyProvisionalCancellationCanRestorePreviousDocument() throws {
    let page = NativePageSession(plugins: true)
    page.begin(try XCTUnwrap(URL(string: "http://127.0.0.1:8899/?view=plugins")), message: "正在加载")
    page.pageDidFinish()
    let document = try XCTUnwrap(page.documentID)
    let revision = page.pageReloadRevision
    page.pageDidStart()
    page.pageDidFail(URLError(.cancelled), provisional: true)
    XCTAssertFalse(page.pageIsLoading)
    XCTAssertFalse(page.hasPageFailure)
    XCTAssertEqual(page.documentID, document)
    page.synchronize(resuming: true)
    XCTAssertEqual(page.pageReloadRevision, revision)
    page.pageDidStart()
    page.pageDidFail(URLError(.cancelled))
    XCTAssertNil(page.documentID)
    XCTAssertTrue(page.hasPageFailure)
  }

  @MainActor
  func testHiddenTerminationDoesNotReloadOrResurrectStoppedSession() throws {
    let page = NativePageSession(plugins: false)
    page.begin(try XCTUnwrap(URL(string: "http://127.0.0.1:8899/")), message: "正在加载")
    page.pageDidFinish()
    let revision = page.pageReloadRevision
    page.recoverTerminatedPage()
    page.synchronize(resuming: true)
    XCTAssertEqual(page.pageReloadRevision, revision)
    XCTAssertNil(page.documentID)
    XCTAssertFalse(page.pageIsLoading)
    page.begin(nil, message: "已停止")
    page.recoverTerminatedPage()
    page.reloadPage()
    XCTAssertNil(page.pageURL)
    XCTAssertFalse(page.hasPageFailure)
    XCTAssertEqual(page.pageMessage, "已停止")
  }

  func testOldNavigationCannotFinishOrFailNewRequest() {
    let first = NSObject(), second = NSObject()
    var gate = NativeNavigationGate<NSObject>()
    gate.request(first)
    XCTAssertTrue(gate.start(first))
    gate.request(second)
    XCTAssertFalse(gate.start(first))
    XCTAssertFalse(gate.complete(first))
    XCTAssertTrue(gate.start(second))
    XCTAssertFalse(gate.complete(first))
    XCTAssertTrue(gate.complete(second))
    XCTAssertFalse(gate.complete(second))
  }

  func testAutomaticRebuildBudgetSurvivesReplacementAndRapidCrashes() {
    var state = NativePageRecovery()
    let start = ContinuousClock.now
    state.fail(.terminated, at: start)
    XCTAssertEqual(state.action(active: false, local: true, resuming: true), .none)
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .rebuild)
    state.retry(automatic: true)
    state.finish(at: start)
    state.fail(.terminated, at: start.advanced(by: .seconds(1)))
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .none)
    state.fail(.stalled, at: start.advanced(by: .seconds(60)))
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .none)
    state.retry(automatic: false)
    state.fail(.stalled)
    XCTAssertEqual(state.action(active: true, local: false, resuming: false), .rebuild)
    state.retry(automatic: true)
    state.finish(at: start)
    state.fail(.terminated, at: start.advanced(by: .seconds(60)))
    XCTAssertEqual(state.action(active: true, local: false, resuming: true), .rebuild)
  }

  func testTransientFailureIsScopedToTheActivePage() {
    var state = NativePageRecovery()
    state.fail(.network)
    XCTAssertEqual(state.action(active: false, local: true, resuming: false), .none)
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .probe)
    XCTAssertEqual(state.action(active: true, local: false, resuming: false), .none)
    XCTAssertEqual(state.action(active: true, local: false, resuming: true), .rebuild)
    state.retry(automatic: true)
    state.fail(.network)
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .none)
    state = NativePageRecovery()
    state.fail(.other)
    XCTAssertEqual(state.action(active: true, local: true, resuming: true), .none)
  }

  func testAuthenticationRecoveryIsLimitedToTheLocalMainPage() throws {
    XCTAssertEqual(NativePageFailure.response(status: 401, localRoot: true), .unauthorized)
    XCTAssertNil(NativePageFailure.response(status: 401, localRoot: false))
    XCTAssertNil(NativePageFailure.response(status: 200, localRoot: true))
    XCTAssertEqual(NativePageFailure.response(status: 503, localRoot: true), .network)
    let base = try XCTUnwrap(URL(string: "http://127.0.0.1:8899/?k=fixture&view=providers"))
    let page = try XCTUnwrap(URL(string: "http://127.0.0.1:8899/?view=routing&locale=zh"))
    let url = try XCTUnwrap(NativeLocalWeb.authenticatedURL(base: base, target: page))
    let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(items.filter { $0.name == "k" }.map(\.value), ["fixture"])
    XCTAssertTrue(items.contains(URLQueryItem(name: "view", value: "routing")))
    for value in ["https://example.invalid/", "http://127.0.0.1:8900/", "http://127.0.0.1:8899/api/", "http://name@127.0.0.1:8899/"] {
      let target = try XCTUnwrap(URL(string: value))
      XCTAssertNil(NativeLocalWeb.authenticatedURL(base: base, target: target))
    }
  }

  func testListenerProbeHasNoLoginDataOrRemoteDestination() throws {
    let base = try XCTUnwrap(URL(string: "http://127.0.0.1:8899/?k=fixture&view=providers#ignored"))
    let request = try XCTUnwrap(NativeLocalWeb.probeRequest(base))
    XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8899/manifest.json")
    XCTAssertEqual(request.httpMethod, "HEAD")
    XCTAssertFalse(request.httpShouldHandleCookies)
    XCTAssertLessThanOrEqual(request.timeoutInterval, 5)
    for value in ["https://example.invalid/", "http://127.0.0.1/", "http://name@127.0.0.1:8899/", "http://127.0.0.1.example.invalid:8899/"] {
      XCTAssertNil(NativeLocalWeb.probeRequest(try XCTUnwrap(URL(string: value))))
    }
  }
}
