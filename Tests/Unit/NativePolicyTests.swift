import Foundation
import XCTest
@testable import Magpie

final class NativePolicyTests: XCTestCase {
  func testHTTPSBaseURLNormalization() throws {
    let url: URL = try NativeEndpointPolicy.validatedBaseURL("https://example.com/magpie/")
    XCTAssertEqual(url.absoluteString, "https://example.com/magpie")
  }

  func testRemoteHTTPRejected() {
    XCTAssertThrowsError(try NativeEndpointPolicy.validatedBaseURL("http://example.com"))
  }

  func testPrivateHTTPAccepted() throws {
    for host: String in ["127.0.0.1", "10.0.0.8", "192.168.1.2", "172.16.0.4", "magpie.local"] {
      let url: URL = try NativeEndpointPolicy.validatedBaseURL("http://\(host):3430")
      XCTAssertEqual(url.host, host)
    }
  }

  func testCredentialsAndUnexpectedQueryRejected() {
    for input: String in ["https://user:password@example.com", "https://example.com?k=secret", "https://example.com#secret", "file:///tmp/config"] {
      XCTAssertThrowsError(try NativeEndpointPolicy.validatedBaseURL(input))
    }
  }

  func testWebKeySeparatedFromPersistedEndpoint() throws {
    let result: (endpoint: URL, webKey: String) = try NativeEndpointPolicy.parseRemoteSignInLink("https://example.com/magpie/?k=fixture-key-12345678")
    XCTAssertNil(result.endpoint.query)
    XCTAssertEqual(result.webKey, "fixture-key-12345678")
  }

  func testExtraSignInParametersRejected() {
    XCTAssertThrowsError(try NativeEndpointPolicy.parseRemoteSignInLink("https://example.com/?k=fixture-key&tracking=1"))
    XCTAssertThrowsError(try NativeEndpointPolicy.parseRemoteSignInLink("https://example.com/?k=fixture-key&k=another-key"))
  }

  func testWebKeyRejectsNewlineAndEmptyInput() {
    XCTAssertFalse(NativeEndpointPolicy.isValidWebKey(""))
    XCTAssertFalse(NativeEndpointPolicy.isValidWebKey("fixture\nsecret"))
    XCTAssertTrue(NativeEndpointPolicy.isValidWebKey("fixture-key-12345678"))
  }

  func testConnectionAddressDisplayPreservesPortAndStripsSecrets() {
    XCTAssertEqual(
      NativeEndpointPolicy.displayEndpointLabel("https://user:pass@example.com:8787/magpie?k=secret#fragment"),
      "https://example.com:8787/magpie"
    )
  }

  func testLocalGatewayInfoDecodesOptionalFields() throws {
    let info: NativeLocalGatewayInfo = try JSONDecoder().decode(
      NativeLocalGatewayInfo.self,
      from: Data(#"{"enabled":false,"requested":false,"addresses":["192.168.1.4"]}"#.utf8)
    )
    XCTAssertFalse(info.enabled)
    XCTAssertEqual(info.addresses, ["192.168.1.4"])
    XCTAssertEqual(info.port, 3425)
    XCTAssertTrue(info.apiKey.isEmpty)
  }

  func testLocalGatewayInfoKeepsGatewayKeyOnlyInResponseValue() throws {
    let info: NativeLocalGatewayInfo = try JSONDecoder().decode(
      NativeLocalGatewayInfo.self,
      from: Data(#"{"enabled":true,"host":"192.168.1.4","port":3425,"localURL":"http://127.0.0.1:3425/v1","lanURL":"https://192.168.1.4:3425/v1","apiKey":"magpie-owned-fixture-key","addresses":["192.168.1.4"]}"#.utf8)
    )
    XCTAssertEqual(info.apiKey, "magpie-owned-fixture-key")
    XCTAssertEqual(info.localURL, "http://127.0.0.1:3425/v1")
    XCTAssertEqual(info.lanURL, "https://192.168.1.4:3425/v1")
  }

  func testSystemLoginUsesSupportedProviderAndLocalCallback() throws {
    let url: String = "https://auth.openai.com/oauth/authorize?response_type=code&state=fixture&code_challenge=fixture&code_challenge_method=S256&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback"
    XCTAssertTrue(NativeLoginPolicy.accepts(try XCTUnwrap(URL(string: url))))
    for other in [url + "&state=second", url.replacingOccurrences(of: "localhost", with: "example.org"), url.replacingOccurrences(of: "auth.openai.com", with: "example.org")] {
      XCTAssertFalse(NativeLoginPolicy.accepts(try XCTUnwrap(URL(string: other))))
    }
    XCTAssertTrue(NativeLoginPolicy.returned(URL(string: "magpie-ios-login://complete")))
    XCTAssertFalse(NativeLoginPolicy.returned(URL(string: "magpie-ios-login://complete?code=sample")))
    XCTAssertFalse(NativeLoginPolicy.returned(URL(string: "magpie://complete")))
  }

  func testBrowserAcceptsWebAddressesAndShowsOnlyTheHost() throws {
    let url: URL = try XCTUnwrap(NativeBrowserURLPolicy.webURL(from: " example.com:8443/path?q=fixture "))
    XCTAssertEqual(url.absoluteString, "https://example.com:8443/path?q=fixture")
    XCTAssertEqual(NativeBrowserURLPolicy.safeHostLabel(for: url), "example.com")
    XCTAssertNotNil(NativeBrowserURLPolicy.webURL(from: "http://127.0.0.1:8080/"))
  }

  func testBrowserRejectsUnsafeAndMalformedAddresses() throws {
    for input: String in ["", "file:///tmp/web.html", "javascript:alert(1)", "https://user:pass@example.org", "https://example.org:65536", "https://example.org/has space", "https://example.org/\npath"] {
      XCTAssertNil(NativeBrowserURLPolicy.webURL(from: input))
    }
    XCTAssertNil(NativeBrowserURLPolicy.externalDestination(from: try XCTUnwrap(URL(string: "magpie-ios-login://complete"))))
  }

  func testRepositoryRoundTripWithoutCredentials() throws {
    let root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let repository: NativeConnectionRepository = NativeConnectionRepository(rootURL: root)
    let value: NativeConnection = NativeConnection(name: "Fixture", endpoint: "https://example.com")
    try repository.save([value])
    XCTAssertEqual(repository.load(), [value])
    let contents: Data = try Data(contentsOf: root.appendingPathComponent("remote-connections.plist"))
    let decoded: Any = try PropertyListSerialization.propertyList(from: contents, options: [], format: nil)
    XCTAssertFalse(String(describing: decoded).contains("fixture-key"))
  }
}
