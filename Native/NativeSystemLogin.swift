import AuthenticationServices
import Foundation
import UIKit

enum NativeLoginPolicy {
  static let callbackScheme: String = "magpie-ios-login"

  static func accepts(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
          let host = url.host, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
    func unique(_ name: String) -> String? {
      let matches: [URLQueryItem] = items.filter { $0.name == name }
      return matches.count == 1 ? matches.first?.value : nil
    }
    guard let address = unique("redirect_uri"), let back = URLComponents(string: address),
          back.scheme == "http", let port = back.port, (1024...65535).contains(port),
          ["127.0.0.1", "localhost"].contains(back.host ?? ""), back.user == nil, back.password == nil,
          back.query == nil, back.fragment == nil, unique("response_type") == "code",
          unique("state")?.isEmpty == false, unique("code_challenge")?.isEmpty == false,
          unique("code_challenge_method") == "S256" else { return false }
    switch (host, url.path) {
    case ("auth.openai.com", "/oauth/authorize"), ("auth.openai.com", "/api/accounts/authorize"):
      return back.path == "/auth/callback"
    case ("accounts.google.com", "/o/oauth2/v2/auth"):
      return ["/oauth2callback", "/oauth-callback"].contains(back.path)
    default:
      return false
    }
  }

  static func returned(_ url: URL?) -> Bool {
    url?.absoluteString == "magpie-ios-login://complete"
  }
}

@MainActor
final class NativeSystemLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var active: ASWebAuthenticationSession?
  private var anchor: UIWindow?
  private var current: URL?

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor ?? ASPresentationAnchor()
  }

  private func mark(_ url: URL, _ enabled: Bool) -> Bool {
    url.absoluteString.withCString { pointer in
      MagpieSystemLogin(UnsafeMutablePointer(mutating: pointer), enabled ? 1 : 0) == 1
    }
  }

  func open(_ url: URL, failure: @escaping (String) -> Void) {
    guard active == nil, NativeLoginPolicy.accepts(url),
          let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
          mark(url, true) else {
      failure("该登录请求已过期或暂不支持系统授权，请从服务商重新打开。")
      return
    }
    anchor = window
    current = url
    let completion: ASWebAuthenticationSession.CompletionHandler = { [weak self] returned, error in
      Task { @MainActor [weak self] in
        guard let self, self.current == url else { return }
        self.clear()
        if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
        if error != nil || !NativeLoginPolicy.returned(returned) {
          failure("系统授权未完成，请返回服务商页面查看登录状态。")
        }
      }
    }
    let session: ASWebAuthenticationSession
    if #available(iOS 17.4, *) {
      session = ASWebAuthenticationSession(url: url, callback: .customScheme(NativeLoginPolicy.callbackScheme), completionHandler: completion)
    } else {
      session = ASWebAuthenticationSession(url: url, callbackURLScheme: NativeLoginPolicy.callbackScheme, completionHandler: completion)
    }
    session.presentationContextProvider = self
    session.prefersEphemeralWebBrowserSession = false
    active = session
    if !session.start() {
      clear()
      failure("无法打开系统授权窗口，请重试或使用系统浏览器。")
    }
  }

  func cancel() {
    active?.cancel()
    clear()
  }

  private func clear() {
    if let current { _ = mark(current, false) }
    current = nil
    active = nil
    anchor = nil
  }
}
