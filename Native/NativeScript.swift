import WebKit

extension WKWebView {
  @MainActor
  func magpieScript(_ source: String, arguments: [String: Any] = [:], reply: @escaping (Result<Any?, Error>) -> Void) {
    MagpieRunWebScript(self, source, arguments) { value, error in
      if let error { reply(.failure(error)) }
      else { reply(.success(value)) }
    }
  }

  @MainActor
  func magpieScript(_ source: String, arguments: [String: Any] = [:]) async throws -> Any? {
    try await withCheckedThrowingContinuation { continuation in
      magpieScript(source, arguments: arguments) { result in
        continuation.resume(with: result)
      }
    }
  }
}
