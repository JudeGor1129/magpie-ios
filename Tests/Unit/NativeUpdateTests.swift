import Foundation
import XCTest
@testable import Magpie

private enum UpdateFixture {
  static func record(_ id: Int, _ tag: String, draft: Bool = false, prerelease: Bool = false) -> String {
    #"{"id":\#(id),"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(prerelease),"published_at":"2026-11-01T00:00:00Z","name":"Title","body":"\u0023\u0023 Notes\n完整正文\n","assets":[]}"#
  }

  static func response(
    _ request: URLRequest, _ json: String, status: Int = 200, headers: [String: String] = [:]
  ) throws -> (Data, URLResponse) {
    let url: URL = try XCTUnwrap(request.url)
    let http: HTTPURLResponse = try XCTUnwrap(HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil, headerFields: headers
    ))
    return (Data(json.utf8), http)
  }

  static func client(_ json: String, status: Int = 200, headers: [String: String] = [:]) -> NativeUpdateClient {
    NativeUpdateClient { request in
      try response(request, json, status: status, headers: headers)
    }
  }
}

final class NativeUpdateTests: XCTestCase {
  func testSemVerOrderAndMetadata() throws {
    let tags: [String] = [
      "v2.0.9", "2.0.10-alpha", "2.0.10-alpha.1", "2.0.10-alpha.beta", "2.0.10-beta.2",
      "2.0.10-beta.11", "2.0.10-rc.1", "2.0.10", "2.0.1000000000000000000000000000", "2.1.0"
    ]
    let versions: [NativeUpdateVersion] = try tags.map { try XCTUnwrap(NativeUpdateVersion($0)) }
    for (left, right) in zip(versions, versions.dropFirst()) { XCTAssertLessThan(left, right) }
    XCTAssertEqual(NativeUpdateVersion("V2.1.0+build.92"), versions.last)
    for invalid in ["", "2.0", "01.2.3", "1.2.3-01", "1.2.3+", "1.2.3+a..b", "v1.2.3/test", "2.3.4\n"] {
      XCTAssertNil(NativeUpdateVersion(invalid))
    }
  }

  func testImportUsesMatchingFullIPAAndDigest() throws {
    let digest: String = String(repeating: "Ab", count: 32)
    let package: NativeUpdatePackage = try XCTUnwrap(NativeUpdatePackage.preferred(in: [
      asset("Magpie.tipa"), asset("OTHER.ipa"), asset("Magpie-unsigned.ipa"),
      asset("MagpieFull-unsigned+2.ipa", digest: "sha256:\(digest)"), asset("MagpieFull-unsigned.ipa")
    ], tag: "v2.1.0"))
    let link: URLComponents = try XCTUnwrap(URLComponents(url: package.importURL, resolvingAgainstBaseURL: false))
    XCTAssertEqual(link.scheme, "loadcontroller")
    XCTAssertEqual(link.host, "import")
    let query: [URLQueryItem] = try XCTUnwrap(link.queryItems)
    XCTAssertEqual(query.first { $0.name == "url" }?.value, package.download.absoluteString)
    XCTAssertEqual(query.first { $0.name == "name" }?.value, "MagpieFull-unsigned+2.ipa")
    XCTAssertEqual(query.first { $0.name == "sha256" }?.value, digest.lowercased())
    let fallback: NativeUpdatePackage = try XCTUnwrap(NativeUpdatePackage.preferred(in: [asset("Magpie.tipa")], tag: "v2.1.0"))
    XCTAssertNil(fallback.sha256)
  }

  func testUntrustedOrInvalidAssetsAreNotImported() {
    let path: String = "github.com/Zerolost/magpie-ios/releases/download/v2.1.0/Magpie.ipa"
    let urls: [String] = [
      "http://\(path)", "https://fake.\(path)", "https://user@\(path)", "https://\(path)?x=a", "https://\(path)#fragment",
      "https://" + path.replacingOccurrences(of: "v2.1.0", with: "v2.1.1"),
      "https://" + path.replacingOccurrences(of: "Zerolost", with: "Other"),
      "https://" + path.replacingOccurrences(of: "Magpie.ipa", with: "..%2FMagpie.ipa")
    ]
    let invalid: [NativeUpdatePackage.Asset] = urls.map { asset("Magpie.ipa", url: $0) } + [
      asset("Magpie.zip"), asset("Magpie.ipa", digest: "sha256:deadbeef"), asset("Other.ipa", url: "https://\(path)"),
      asset("Magpie.ipa", state: "starter"), asset("Magpie.ipa", size: 0)
    ]
    XCTAssertNil(NativeUpdatePackage.preferred(in: invalid, tag: "v2.1.0"))
    XCTAssertNil(NativeUpdatePackage.preferred(in: [], tag: "v2.1.0"))
  }

  private func asset(
    _ name: String, url: String? = nil, state: String = "uploaded", size: Int64 = 1, digest: String? = nil
  ) -> NativeUpdatePackage.Asset {
    let download: String = url ?? "https://github.com/Zerolost/magpie-ios/releases/download/v2.1.0/\(name)"
    return NativeUpdatePackage.Asset(name: name, state: state, size: size, browserDownloadURL: download, digest: digest)
  }

  func testEveryPageIsReadFromTheFixedEndpointAndNotesAreUnchanged() async throws {
    let client: NativeUpdateClient = NativeUpdateClient { request in
      let url: URL = try XCTUnwrap(request.url)
      XCTAssertEqual(url.host, "api.github.com")
      XCTAssertEqual(url.path, "/repos/Zerolost/magpie-ios/releases")
      XCTAssertFalse(request.httpShouldHandleCookies)
      if url.query == "per_page=100&page=1" {
        let records: [String] = [
          UpdateFixture.record(1, "2.0.9"), UpdateFixture.record(2, "2.0.10+build"),
          UpdateFixture.record(3, "2.0.11"), UpdateFixture.record(4, "2.0.12-rc.1")
        ]
        return try UpdateFixture.response(request, "[\(records.joined(separator: ","))]", headers: [
          "Link": "<https://invalid.example/not-github>; rel=\"next\", <x>; rel=\"last\""
        ])
      }
      guard url.query == "per_page=100&page=2" else { throw NativeUpdateError.invalidResponse }
      let records: [String] = [
        UpdateFixture.record(3, "2.0.11"), UpdateFixture.record(5, "v2.0.13", prerelease: true),
        UpdateFixture.record(6, "3.0.0", draft: true), UpdateFixture.record(7, "legacy"),
        UpdateFixture.record(8, "2.1.0")
      ]
      return try UpdateFixture.response(request, "[\(records.joined(separator: ","))]")
    }
    let current: NativeUpdateVersion = try XCTUnwrap(NativeUpdateVersion("2.0.10"))
    let releases: [NativeUpdateRelease] = try await client.releases(after: current)
    XCTAssertEqual(releases.map(\.id), [8, 5, 4, 3])
    XCTAssertEqual(releases.map(\.isPrerelease), [false, true, true, false])
    XCTAssertEqual(releases.first?.notes, "## Notes\n完整正文\n")
    XCTAssertNil(releases.first?.package)
  }

  func testBadPagesDoNotMasqueradeAsSuccessfulChecks() async throws {
    let cases: [(NativeUpdateClient, NativeUpdateError)] = [
      (UpdateFixture.client("[]", status: 429), .rateLimited),
      (UpdateFixture.client("[]", status: 403, headers: ["X-RateLimit-Remaining": "0"]), .rateLimited),
      (UpdateFixture.client("[]", status: 500), .http(500)),
      (UpdateFixture.client("{}"), .invalidResponse),
      (UpdateFixture.client("[{}]"), .invalidResponse),
      (UpdateFixture.client("[\(UpdateFixture.record(1, "bad"))]"), .invalidResponse),
      (UpdateFixture.client("[\(UpdateFixture.record(2, "2.1.0"))]", headers: ["Link": "<x>; rel=\"next\""]), .invalidResponse)
    ]
    let version: NativeUpdateVersion = try XCTUnwrap(NativeUpdateVersion("2.0.10"))
    for (client, expected) in cases {
      do {
        _ = try await client.releases(after: version)
        XCTFail("Invalid response accepted")
      } catch {
        XCTAssertEqual(error as? NativeUpdateError, expected)
      }
    }
  }

  @MainActor
  func testAutomaticCheckIsOptInThrottledAndSkipsOnlyTheSelectedVersion() async throws {
    let name: String = "magpie.updates.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let stable: String = UpdateFixture.record(1, "2.1.0")
    let beta: String = UpdateFixture.record(2, "2.2.0-beta")
    let client: NativeUpdateClient = UpdateFixture.client("[\(stable),\(beta)]")
    let center: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: false, defaults: prefs, client: client)
    center.checkIfNeeded()
    XCTAssertEqual(center.status, .idle)
    XCTAssertFalse(center.automatic)
    center.setAutomatic(true)
    await center.checkTask?.value
    let prompt: NativeUpdateCenter.Prompt = try XCTUnwrap(center.prompt)
    XCTAssertEqual(prompt.release.id, 1)
    center.dismiss(prompt, choice: .skipVersion)
    XCTAssertTrue(center.automatic)
    center.checkIfNeeded()
    XCTAssertNil(center.checkTask)
    prefs.removeObject(forKey: "magpie.updates.lastAttempt")
    prefs.removeObject(forKey: "magpie.updates.lastSuccess")
    let next: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: false, defaults: prefs, client: client)
    next.checkIfNeeded()
    await next.checkTask?.value
    XCTAssertEqual(next.status, .checked)
    XCTAssertNil(next.prompt)
    XCTAssertEqual(next.releases.map(\.id), [2, 1])
    prefs.removeObject(forKey: "magpie.updates.lastAttempt")
    prefs.removeObject(forKey: "magpie.updates.lastSuccess")
    let newer: NativeUpdateClient = UpdateFixture.client("[\(stable),\(UpdateFixture.record(3, "2.2.0"))]")
    let subsequent: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: false, defaults: prefs, client: newer)
    subsequent.checkIfNeeded()
    await subsequent.checkTask?.value
    XCTAssertEqual(subsequent.prompt?.release.id, 3)
    next.checkManually()
    await next.checkTask?.value
    XCTAssertEqual(next.releases.map(\.id), [2, 1])
    let manual: NativeUpdateCenter.Prompt = try XCTUnwrap(next.prompt)
    XCTAssertEqual(manual.release.id, 2)
    next.dismiss(prompt, choice: .disableAutomatic)
    XCTAssertTrue(next.automatic)
    next.dismiss(manual, choice: .disableAutomatic)
    XCTAssertFalse(next.automatic)
    XCTAssertNil(next.prompt)
  }

  @MainActor
  func testTestingModeCancelRetryAndOfflineOutcomes() async throws {
    let name: String = "magpie.updates.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let client: NativeUpdateClient = UpdateFixture.client("[\(UpdateFixture.record(1, "2.1.0"))]")
    let testing: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: true, defaults: prefs, client: client)
    testing.setAutomatic(true)
    testing.checkIfNeeded()
    testing.checkManually()
    XCTAssertNil(testing.checkTask)
    XCTAssertEqual(testing.status, .idle)
    let center: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: false, defaults: prefs, client: client)
    center.checkManually()
    let old: Task<Void, Never> = try XCTUnwrap(center.checkTask)
    center.cancel()
    XCTAssertEqual(center.status, .cancelled)
    center.checkManually()
    await center.checkTask?.value
    await old.value
    XCTAssertEqual(center.status, .checked)
    XCTAssertEqual(center.prompt?.release.id, 1)
    let offline: NativeUpdateClient = NativeUpdateClient { _ in throw URLError(.notConnectedToInternet) }
    let retry: NativeUpdateCenter = NativeUpdateCenter(currentVersion: "2.0.0", isUITest: false, defaults: prefs, client: offline)
    retry.checkManually()
    await retry.checkTask?.value
    XCTAssertEqual(retry.status, .failed("网络不可用，请联网后重试。"))
    XCTAssertTrue(retry.releases.isEmpty)
    XCTAssertNil(retry.prompt)
  }
}
