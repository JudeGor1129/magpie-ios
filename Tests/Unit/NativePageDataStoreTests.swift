import Foundation
import WebKit
import XCTest
@testable import Magpie

final class NativePageDataStoreTests: XCTestCase {
  @MainActor
  func testTemporaryStoresAreScopedToConnectionAndHost() {
    let stores = NativePageDataStores(persistentRemote: false)
    let first = UUID(), second = UUID()
    let local = stores.store(for: nil)
    let remote = stores.store(for: first)
    let other = stores.store(for: second)
    XCTAssertTrue(local === WKWebsiteDataStore.default())
    XCTAssertTrue(stores.owns(local, for: nil))
    XCTAssertFalse(remote.isPersistent)
    XCTAssertFalse(other.isPersistent)
    XCTAssertTrue(stores.store(for: first) === remote)
    XCTAssertFalse(remote === other)
    XCTAssertFalse(stores.owns(local, for: first))
    XCTAssertFalse(stores.owns(remote, for: nil))
    XCTAssertFalse(stores.owns(remote, for: second))
    XCTAssertFalse(stores.owns(.nonPersistent(), for: first))
    XCTAssertFalse(NativePageDataStores(persistentRemote: false).owns(remote, for: first))
    stores.removeTemporaryStore(for: first)
    XCTAssertFalse(stores.owns(remote, for: first))
    XCTAssertFalse(stores.store(for: first) === remote)
    XCTAssertTrue(stores.store(for: second) === other)
  }

  @MainActor
  func testTemporaryCookieDoesNotFollowAnotherInstanceOrRecreation() async throws {
    let stores = NativePageDataStores(persistentRemote: false)
    let first = UUID(), second = UUID()
    let marker = try XCTUnwrap(HTTPCookie(properties: [
      .name: "magpie_isolation", .value: "fixture", .domain: "example.invalid", .path: "/"
    ]))
    let cookieStore = stores.store(for: first).httpCookieStore
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      cookieStore.setCookie(marker) { done.resume() }
    }
    @MainActor
    func containsMarker(_ id: UUID) async -> Bool {
      await withCheckedContinuation { done in
        stores.store(for: id).httpCookieStore.getAllCookies { cookies in
          done.resume(returning: cookies.contains { $0.name == marker.name && $0.value == marker.value })
        }
      }
    }
    let original = await containsMarker(first)
    let other = await containsMarker(second)
    stores.removeTemporaryStore(for: first)
    let recreated = await containsMarker(first)
    XCTAssertTrue(original)
    XCTAssertFalse(other)
    XCTAssertFalse(recreated)
  }

  @MainActor
  func testUsageRequiresCurrentWebViewAndInstanceEvenAtSameURL() throws {
    let stores = NativePageDataStores(persistentRemote: false)
    let home = NativePageSession(plugins: false, stores: stores)
    let plugins = NativePageSession(plugins: true, stores: stores)
    let first = UUID(), second = UUID()
    let url = try XCTUnwrap(URL(string: "https://example.invalid/magpie"))
    home.begin(url, store: first, message: "")
    plugins.begin(url, store: first, message: "")
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = home.websiteDataStore
    let web = WKWebView(frame: .zero, configuration: configuration)
    home.cache(web)
    XCTAssertTrue(home.owns(web))
    XCTAssertTrue(plugins.websiteDataStore === home.websiteDataStore)
    XCTAssertFalse(plugins.owns(web))
    home.evict()
    XCTAssertFalse(home.owns(web))
    XCTAssertTrue(home.websiteDataStore === configuration.websiteDataStore)
    home.begin(url, store: second, message: "")
    home.cache(web)
    XCTAssertNil(home.retained)
    XCTAssertNil(home.controls.webView)
    XCTAssertFalse(home.owns(web))
    home.begin(url, message: "")
    XCTAssertTrue(home.websiteDataStore === WKWebsiteDataStore.default())
    XCTAssertTrue(plugins.websiteDataStore === configuration.websiteDataStore)
    XCTAssertFalse(home.owns(web))
    plugins.cache(web)
    XCTAssertTrue(plugins.owns(web))
    stores.removeTemporaryStore(for: first)
    XCTAssertFalse(plugins.owns(web))
    XCTAssertFalse(plugins.websiteDataStore === configuration.websiteDataStore)
    XCTAssertFalse(plugins.owns(web))
  }

  @MainActor
  func testSystemStoreSelection() {
    let stores = NativePageDataStores()
    let id = UUID()
    let store = stores.store(for: id)
    XCTAssertTrue(stores.owns(store, for: id))
    XCTAssertFalse(stores.owns(store, for: UUID()))
    XCTAssertFalse(stores.owns(.nonPersistent(), for: nil))
    if #available(iOS 17.0, *) {
      XCTAssertTrue(store.isPersistent)
      XCTAssertEqual(store.identifier, id)
      WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
    } else {
      XCTAssertFalse(store.isPersistent)
      XCTAssertTrue(stores.store(for: id) === store)
    }
  }
}
