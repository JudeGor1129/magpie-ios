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

  var title: String {
    switch self {
    case .refresh: return "刷新当前页数据"
    case .search: return "查找设置"
    case .settings: return "网页设置"
    case .back: return "返回上一页"
    case .agents: return "智能体"
    case .sessions: return "会话"
    case .library: return "资源库"
    case .artifacts: return "制品"
    case .providers: return "供应商"
    case .routing: return "路由"
    case .groups: return "路由组"
    case .gateway: return "网关"
    case .usage: return "用量"
    case .masking: return "脱敏"
    case .plugins: return "插件"
    }
  }

  static func pages(isRemote: Bool) -> [Self] {
    allCases.filter { $0.isPage && (isRemote || $0 != .agents) }
  }

  static func displayedPage(_ name: String, isRemote: Bool) -> Self? {
    if name == "settings" { return .settings }
    guard let command = Self(rawValue: name), command.isPage,
          isRemote || command != .agents else { return nil }
    return command
  }

  var selector: String {
    isPage ? "#nav button[data-view=\"\(rawValue)\"]" : "#\(rawValue)"
  }
}

@MainActor
final class NativePageControls: ObservableObject {
  weak var webView: WKWebView?
  @Published private(set) var current: NativePageCommand?
  private var instance: UUID?

  func selection(for model: NativeHostModel) -> NativePageCommand? {
    guard model.pageURL != nil, model.pageDataStoreIdentifier == instance else { return nil }
    return current
  }

  func display(_ name: String, in model: NativeHostModel) {
    let page = NativePageCommand.displayedPage(name, isRemote: model.pageIsRemote)
    guard current != page || instance != model.pageDataStoreIdentifier else { return }
    instance = model.pageDataStoreIdentifier
    current = page
  }

  static let channel = "magpieDisplayedPage"
  static let navigationScript: String = """
  (() => {
    if (!document.body?.matches('body.web.window')) return
    const pages = new Set([\(NativePageCommand.pages(isRemote: true).map { "'\($0.rawValue)'" }.joined(separator: ",")), 'settings'])
    let previous
    const report = () => {
      const main = document.querySelector('body > main.view[id^="view-"]:not([hidden])')
      const key = main?.id.slice(5)
      const page = key === 'gallery' ? 'groups' : pages.has(key) ? key : 'other'
      if (page === previous) return
      previous = page
      window.webkit.messageHandlers.\(channel).postMessage(page)
    }
    const observer = new MutationObserver(report)
    const watch = () => {
      for (const main of document.querySelectorAll('body > main.view')) {
        observer.observe(main, {attributes: true, attributeFilter: ['hidden']})
      }
      report()
    }
    new MutationObserver(watch).observe(document.body, {childList: true})
    window.addEventListener('pageshow', () => { previous = undefined; report() })
    watch()
  })()
  """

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
        body.web.window #view-providers { padding-bottom: 0; scroll-padding-bottom: 50px; }
        body.web.window #view-providers .after-list {
          bottom: 0; margin: 0; padding: 3px 4px; background: var(--ground);
        }
        body.web.window #view-providers .after-list::before { inset: -1px -12px 0; mask-image: none; -webkit-mask-image: none; }
        body.web.window #addProvider { min-height: 44px; padding: 0 8px; }
        body.web.window #view-plugins { padding-top: 0; scroll-padding-bottom: 64px; }
        body.web.window #view-plugins .pm-head {
          top: 0; margin: 0; padding: 4px 0 7px; background: var(--ground); gap: 6px 10px;
        }
        body.web.window #view-plugins .pm-head::before { inset: 0 -12px; border-radius: 0; }
        body.web.window #view-plugins .pm-manual { padding: 6px; margin: 0; gap: 4px; }
        body.web.window #view-plugins .pm-manual::before { top: -4px; }
        body.web.window #view-plugins :is(.pm-find input,.pm-minput,.pm-reg-input) { font-size: 16px; }
        body.web.window #view-plugins :is(.pm-find,.pm-minput) { height: 38px; border-radius: 11px; }
        body.web.window #view-plugins :is(.pm-mrow button,.pm-mirror,.lib-tabs .opt,.pm-act) { min-height: 36px; }
        body.web.window #view-plugins :is(.pm-hero,.pm-rank,.pm-list,.pm-row,.pm-rec,.pm-bar) { min-width: 0; max-width: 100%; }
        body.web.window #view-plugins :is(.pm-md,.pm-meta,.pm-desc,.pm-fact .v) { overflow-wrap: anywhere; min-width: 0; }
        body.web.window #view-plugins :is(.pm-md pre,.pm-md table) { max-width: 100%; overflow: auto; display: block; }
        @media (max-width: 580px) {
          body.web.window #view-plugins .pm-find { flex: 1 1 100%; width: 100%; }
          body.web.window #view-plugins .pm-mlabel { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
          body.web.window #view-plugins .pm-hero { padding: 12px; }
          body.web.window #view-plugins .pm-act::before { top: -4px; bottom: -4px; }
          body.web.window #view-plugins .pm-mrow { flex: 1 1 100%; gap: 6px; }
          body.web.window #view-plugins .pm-minput { font-family: inherit; }
          body.web.window #view-plugins .pm-minput::placeholder { font-size: 13px; }
        }
        @media (max-height: 440px) {
          body.web.window #view-plugins :is(.pm-head,.pm-manual) { position: relative; }
          body.web.window #view-plugins { scroll-padding: 6px; }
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
  let button = document.querySelector(selector)
  if (selector === '#navBack') {
    const back = [...document.querySelectorAll('main.view:not([hidden]) button[data-back]')]
      .find(node => !node.disabled && node.getClientRects().length)
    if (back) button = back
    if (button?.hidden) return false
  }
  if (!(button instanceof HTMLButtonElement) || button.disabled) return false
  button.click()
  return true
  """

  func perform(_ command: NativePageCommand, model: NativeHostModel) {
    guard command != .agents || model.pageIsRemote else { return }
    guard let webView, let page = webView.url, let target = model.pageURL,
          !model.pageIsLoading, !webView.isLoading,
          page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      model.setNotice("请等页面加载完成再试。")
      return
    }
    webView.magpieScript(Self.clickScript, arguments: ["selector": command.selector]) { [weak self, weak model, weak webView] result in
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
