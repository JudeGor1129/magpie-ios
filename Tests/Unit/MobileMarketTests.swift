import Foundation
import XCTest
@testable import Magpie

final class MobileMarketTests: XCTestCase {
  private let packageSpec: String = "@magpie-community/middleware-param-override@0.1.0"
  private let packageName: String = "@magpie-community/middleware-param-override"

  func testPinnedMarketplaceMiddlewareInstallsLoadsAndUninstallsThroughLocalAPI() async throws {
    let root: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("MagpieUITest-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var coreStarted: Bool = false
    defer {
      if coreStarted { MagpieStop() }
      try? FileManager.default.removeItem(at: root)
    }

    let coreURL: URL = try startCore(rootPath: root.path)
    coreStarted = true
    let configuration: URLSessionConfiguration = .ephemeral
    configuration.timeoutIntervalForRequest = 330
    configuration.timeoutIntervalForResource = 340
    configuration.httpShouldSetCookies = true
    configuration.httpCookieAcceptPolicy = .always
    let session: URLSession = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }

    do {
      try await signIn(session: session, coreURL: coreURL)
      let initial: [String: Any] = try await getPlugins(session: session, coreURL: coreURL)
      try require(pluginEntry(spec: packageSpec, in: initial) == nil, "isolated Core already contains \(packageSpec)")

      let add: MobileMarketHTTPResponse = try await send(
        session: session,
        coreURL: coreURL,
        path: "/api/plugins/add",
        method: "POST",
        body: ["spec": packageSpec],
        timeout: 315
      )
      try requireSuccess(add, operation: "install \(packageSpec)")
      let installedState: [String: Any] = try await getPlugins(session: session, coreURL: coreURL)
      guard let installed: [String: Any] = pluginEntry(spec: packageSpec, in: installedState) else {
        throw MobileMarketTestFailure(message: "POST /api/plugins/add returned success but /api/plugins omitted \(packageSpec)")
      }
      try require(installed["version"] as? String == "0.1.0", "installed package version did not match pinned 0.1.0")
      try require(installed["pinned"] as? Bool == true, "installed exact npm spec was not reported as pinned")
      try require(installed["isMiddleware"] as? Bool == true, "installed package was not identified as middleware")
      try require(installed["middlewareOnly"] as? Bool == true, "installed package was not identified as middleware-only")
      guard let middleware: [String: Any] = installed["middleware"] as? [String: Any] else {
        throw MobileMarketTestFailure(message: "installed middleware has no runtime state")
      }
      try require((middleware["error"] as? String ?? "").isEmpty, "middleware failed to load: \(middleware["error"] as? String ?? "unknown error")")
      try require((middleware["hooks"] as? [String] ?? []).contains("onRequest"), "middleware runtime did not register onRequest")
      try require((middleware["failures"] as? Int ?? 0) == 0, "middleware runtime reported failures")

      let remove: MobileMarketHTTPResponse = try await send(
        session: session,
        coreURL: coreURL,
        path: "/api/plugins/remove",
        method: "POST",
        body: ["spec": packageSpec],
        timeout: 15
      )
      try requireSuccess(remove, operation: "uninstall \(packageSpec)")
      let finalState: [String: Any] = try await getPlugins(session: session, coreURL: coreURL)
      try require(pluginEntry(spec: packageSpec, in: finalState) == nil, "removed package remained in /api/plugins")
    } catch {
      let original: String = error.localizedDescription
      let cleanup: String
      do {
        let remove: MobileMarketHTTPResponse = try await send(
          session: session,
          coreURL: coreURL,
          path: "/api/plugins/remove",
          method: "POST",
          body: ["spec": packageSpec],
          timeout: 15
        )
        try requireSuccess(remove, operation: "failure cleanup uninstall \(packageSpec)")
        cleanup = "uninstall request accepted"
      } catch {
        cleanup = "uninstall request failed: \(error.localizedDescription)"
      }
      throw MobileMarketTestFailure(message: "\(original); cleanup: \(cleanup)")
    }
  }

  private func startCore(rootPath: String) throws -> URL {
    let reply: UnsafeMutablePointer<CChar>? = rootPath.withCString { path in
      MagpieStart(UnsafeMutablePointer(mutating: path))
    }
    guard let reply else {
      throw MobileMarketTestFailure(message: "MagpieStart returned null")
    }
    defer { MagpieFree(reply) }
    let text: String = String(cString: reply)
    guard let data: Data = text.data(using: .utf8),
          let object: [String: Any] = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw MobileMarketTestFailure(message: "MagpieStart returned invalid JSON")
    }
    if let error: String = object["error"] as? String, !error.isEmpty {
      throw MobileMarketTestFailure(message: "MagpieStart failed: \(error)")
    }
    guard let rawURL: String = object["url"] as? String,
          let url: URL = URL(string: rawURL),
          let components: URLComponents = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme == "http",
          ["127.0.0.1", "localhost", "::1"].contains(components.host ?? ""),
          components.queryItems?.contains(where: { $0.name == "k" && !($0.value ?? "").isEmpty }) == true else {
      throw MobileMarketTestFailure(message: "MagpieStart did not return a loopback HTTP URL with a session key")
    }
    return url
  }

  private func signIn(session: URLSession, coreURL: URL) async throws {
    guard var components: URLComponents = URLComponents(url: coreURL, resolvingAgainstBaseURL: false),
          let key: String = components.queryItems?.first(where: { $0.name == "k" })?.value else {
      throw MobileMarketTestFailure(message: "local Core URL has no session key")
    }
    components.path = "/"
    components.queryItems = [URLQueryItem(name: "k", value: key)]
    guard let url: URL = components.url else {
      throw MobileMarketTestFailure(message: "could not prepare local Web sign-in request")
    }
    var request: URLRequest = URLRequest(url: url, timeoutInterval: 15)
    request.httpMethod = "GET"
    let (_, response): (Data, URLResponse) = try await session.data(for: request)
    guard let http: HTTPURLResponse = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw MobileMarketTestFailure(message: "local Web sign-in did not finish with HTTP 200")
    }
  }

  private func getPlugins(session: URLSession, coreURL: URL) async throws -> [String: Any] {
    let response: MobileMarketHTTPResponse = try await send(
      session: session,
      coreURL: coreURL,
      path: "/api/plugins",
      method: "GET",
      timeout: 15
    )
    try requireSuccess(response, operation: "read /api/plugins")
    return response.object
  }

  private func send(
    session: URLSession,
    coreURL: URL,
    path: String,
    method: String,
    body: [String: String]? = nil,
    timeout: TimeInterval
  ) async throws -> MobileMarketHTTPResponse {
    guard var components: URLComponents = URLComponents(url: coreURL, resolvingAgainstBaseURL: false) else {
      throw MobileMarketTestFailure(message: "local Core URL could not be parsed")
    }
    components.path = path
    components.queryItems = nil
    guard let url: URL = components.url else {
      throw MobileMarketTestFailure(message: "could not construct local API URL for \(path)")
    }
    var request: URLRequest = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = method
    if let body {
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response): (Data, URLResponse) = try await session.data(for: request)
    guard let http: HTTPURLResponse = response as? HTTPURLResponse else {
      throw MobileMarketTestFailure(message: "\(method) \(path) returned a non-HTTP response")
    }
    guard let object: [String: Any] = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw MobileMarketTestFailure(message: "\(method) \(path) returned non-JSON HTTP \(http.statusCode)")
    }
    return MobileMarketHTTPResponse(status: http.statusCode, object: object)
  }

  private func pluginEntry(spec: String, in state: [String: Any]) -> [String: Any]? {
    guard let plugins: [[String: Any]] = state["plugins"] as? [[String: Any]] else { return nil }
    return plugins.first(where: { $0["spec"] as? String == spec })
  }

  private func requireSuccess(_ response: MobileMarketHTTPResponse, operation: String) throws {
    guard response.status == 200, (response.object["error"] as? String ?? "").isEmpty else {
      let message: String = response.object["error"] as? String ?? "HTTP \(response.status)"
      throw MobileMarketTestFailure(message: "\(operation): \(message)")
    }
  }

  private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw MobileMarketTestFailure(message: message) }
  }
}

private struct MobileMarketHTTPResponse {
  var status: Int
  var object: [String: Any]
}

private struct MobileMarketTestFailure: LocalizedError {
  var message: String
  var errorDescription: String? { message }
}
