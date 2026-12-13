import SwiftUI
import WebKit

enum NativePageCommand: String, CaseIterable {
  case refresh = "sync"
  case search = "find"
  case settings = "prefs"
  case back = "navBack"
  case agents, sessions, library, artifacts, providers, routing, groups, gateway, usage, masking, plugins

  var isPage: Bool {
    switch self {
    case .refresh, .search, .settings, .back: return false
    default: return true
    }
  }

  var selector: String {
    isPage ? "#nav button[data-view=\"\(rawValue)\"]" : "#\(rawValue)"
  }
}

@MainActor
final class NativePageControls: ObservableObject {
  weak var webView: WKWebView?

  static let shellScript: String = """
  (() => {
    const install = () => {
      const root = document.documentElement
      if (!root || document.getElementById('magpie-ios-native-shell')) return
      const style = document.createElement('style')
      style.id = 'magpie-ios-native-shell'
      style.textContent = `
        body.web.window {
          --tabbar: 0px !important;
          --side-w: 0px !important;
          padding: 0 !important;
        }
        body.web.window > header.top,
        body.web.window > #side {
          display: none !important;
        }
      `
      root.appendChild(style)
    }
    if (document.documentElement) install()
    else document.addEventListener('DOMContentLoaded', install, {once: true})
  })()
  """

  static let clickScript: String = """
  if (!document.body.matches('body.web.window')) return false
  const button = document.querySelector(selector)
  if (!(button instanceof HTMLButtonElement) || button.disabled || (selector === '#navBack' && button.hidden)) return false
  button.click()
  return true
  """

  func perform(_ command: NativePageCommand, model: NativeHostModel) {
    guard let webView, let page = webView.url, let target = model.pageURL,
          !model.pageIsLoading, !webView.isLoading,
          page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      model.setNotice("请等页面加载完成再试。")
      return
    }
    webView.callAsyncJavaScript(Self.clickScript, arguments: ["selector": command.selector], in: nil, in: .defaultClient) { [weak self, weak model, weak webView] result in
      guard let model, let webView, self?.webView === webView, model.pageURL == target else { return }
      if case .success(let value) = result, (value as? Bool) == true { return }
      if command.isPage {
        model.openWebView(command.rawValue)
      } else {
        model.setNotice(command == .back ? "当前没有可返回的页面。" : "此实例暂不支持该操作。")
      }
    }
  }
}
