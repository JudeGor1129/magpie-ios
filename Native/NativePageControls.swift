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
  weak var session: NativePageSession?
  func reset() {
    current = nil
    instance = nil
  }
  weak var webView: WKWebView?
  @Published private(set) var current: NativePageCommand?
  private var instance: UUID?

  func selection(for model: NativeHostModel) -> NativePageCommand? {
    guard let session, session.pageURL != nil, session.pageDataStoreIdentifier == instance else { return nil }
    return current
  }

  func display(_ name: String, in model: NativeHostModel) {
    guard let session else { return }
    let page = NativePageCommand.displayedPage(name, isRemote: session.pageIsRemote)
    guard current != page || instance != session.pageDataStoreIdentifier else { return }
    instance = session.pageDataStoreIdentifier
    current = page
  }

  private static var longProviderList: String {
    #if DEBUG
    let environment = ProcessInfo.processInfo.environment
    if environment["MAGPIE_UI_TEST"] == "1", environment["MAGPIE_UI_LONG_PROVIDERS"] == "1" {
      return """
      const list = document.querySelector('#view-providers > #providers')
      const sheet = document.getElementById('addSheet')
      if (list && sheet) {
        const populate = () => {
          if (sheet.hidden || list.childElementCount) return
          const rows = document.createDocumentFragment()
          for (let i = 1; i <= 48; i++) {
            const row = document.createElement('div')
            row.className = 'row provider'
            row.textContent = `列表供应商 ${i}`
            rows.append(row)
          }
          list.append(rows)
          list.hidden = false
        }
        const redraw = new MutationObserver(populate)
        redraw.observe(list, {childList: true})
        redraw.observe(sheet, {attributeFilter: ['hidden']})
        populate()
      }
      """
    }
    #endif
    return ""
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
    const watch = main => observer.observe(main, {attributeFilter: ['hidden']})
    const observer = new MutationObserver(records => {
      let changed = false
      for (const record of records) {
        if (record.type === 'attributes') {
          changed = true
          continue
        }
        for (const node of record.addedNodes) {
          if (!node.matches?.('main.view')) continue
          watch(node)
          if (!node.hidden) changed = true
        }
        for (const node of record.removedNodes) {
          if (node.matches?.('main.view') && !node.hidden) changed = true
        }
      }
      if (changed) report()
    })
    observer.observe(document.body, {childList: true})
    document.querySelectorAll('body > main.view').forEach(watch)
    window.addEventListener('pageshow', event => {
      if (!event.persisted) return
      previous = undefined
      report()
    })
    report()
    \(longProviderList)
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
        html:has(> body.web.window) { overflow-x: clip; }
        body.web.window {
          --tabbar: calc(var(--magpie-tab-inset, 0px) / var(--wz, 1)) !important;
          --side-w: 0px !important;
          padding: 0 !important;
          overflow-x: hidden;
        }
        body.web.window > main.view {
          --page-end: 8px;
          padding-bottom: calc(var(--tabbar) + var(--page-end));
          scroll-padding-bottom: calc(var(--tabbar) + var(--page-end));
        }
        @media (max-width: 760px), (pointer: coarse) and (max-width: 1024px) {
          body.web.window > main.view { --page-end: 12px; }
        }
        body.web.window > main.view.plugin-page { --page-end: 0px; }
        body.web.window .lib-savebar { bottom: calc(var(--tabbar) + 8px); }
        body.web.window .lib-pickbar { bottom: calc(var(--tabbar) + 12px); }
        body.web.window :is(.view-foot,.led-hscroll) { bottom: var(--tabbar); }
        body.web.window > .view-ends { margin-bottom: var(--tabbar); }
        body.web.window > header.top,
        body.web.window > #side {
          display: none !important;
        }
        body.web.window > :is(#view-providers,#view-plugins) {
          min-width: 0; max-width: 100%; overflow-x: hidden; overscroll-behavior-x: none;
          scroll-padding-bottom: calc(var(--tabbar) + var(--page-end));
        }
        body.web.window > :is(#view-providers,#view-plugins) > * { min-width: 0; max-width: 100%; }
        body.web.window #view-providers :is(.pv-head,.pv-sel,.row.provider > .uses) { flex-wrap: wrap; max-width: 100%; }
        body.web.window #view-providers :is(.excluded,#fileError,#movable) { overflow-wrap: anywhere; }
        body.web.window #view-providers .pv-q { min-width: 0; flex: 0 1 220px; }
        body.web.window #view-providers :is(.add-tools,.provider-discovery .actions) { min-width: 0; max-width: 100%; }
        body.web.window #addSheet .grid { grid-template-columns: repeat(auto-fill, minmax(min(100%, 220px), 1fr)); }
        body.web.window #addSheet .grid:has(> .tile.two) { grid-template-columns: repeat(auto-fill, minmax(min(100%, 260px), 1fr)); }
        body.web.window #view-providers > .after-list,
        body.web.window #view-plugins .pm-manual {
          position: relative; inset: auto; z-index: auto; margin: 0;
        }
        body.web.window #view-providers > .after-list::before,
        body.web.window #view-plugins .pm-manual::before { content: none; }
        body.web.window #view-providers > .after-list { padding: 3px 4px; }
        body.web.window #view-providers:not(.loading) > .after-list.away { opacity: 1; visibility: visible; }
        body.web.window #addProvider { min-height: 44px; padding: 0 8px; }
        body.web.window #view-plugins { padding-top: 0; }
        body.web.window #view-plugins > .pm-head {
          position: sticky; inset: 0 auto auto; height: auto; flex-wrap: wrap;
          margin: 0; padding: 4px 0 7px; background: var(--ground); gap: 6px 10px;
        }
        body.web.window.side-nav #view-plugins .lib-tabs:not([hidden]) { display: inline-flex !important; }
        body.web.window #view-plugins > .pm-head::before { inset: 0; border-radius: 0; }
        body.web.window #view-plugins .pm-manual { padding: 6px; gap: 4px; }
        body.web.window #view-plugins .pm-grid { grid-template-columns: repeat(auto-fill, minmax(min(100%, 262px), 1fr)); }
        body.web.window #view-plugins :is(.pm-stats,.pm-hact) { flex-wrap: wrap; }
        body.web.window #view-plugins :is(.pm-find input,.pm-minput,.pm-reg-input) { font-size: 16px; }
        body.web.window #view-plugins :is(.pm-find,.pm-minput) { height: 38px; border-radius: 11px; }
        body.web.window #view-plugins :is(.pm-mrow button,.pm-mirror,.lib-tabs .opt,.pm-act) { min-height: 36px; }
        body.web.window #view-plugins :is(.pm-hero,.pm-rank,.pm-list,.pm-row,.pm-rec,.pm-bar) { min-width: 0; max-width: 100%; }
        body.web.window #view-plugins :is(.pm-md,.pm-meta,.pm-desc,.pm-fact .v,.pm-empty,.pm-foot,.pm-opts-err) { overflow-wrap: anywhere; min-width: 0; }
        body.web.window #view-plugins :is(.pm-md pre,.pm-table,.pm-bar .segs) { max-width: 100%; overflow-x: auto; }
        @media (max-width: 580px) {
          body.web.window #view-providers .pv-q { flex: 1 1 120px; }
          body.web.window #view-plugins .pm-find { flex: 1 1 100%; width: 100%; }
          body.web.window #view-plugins .pm-mlabel { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
          body.web.window #view-plugins .pm-hero { padding: 12px; }
          body.web.window #view-plugins .pm-act::before { top: -4px; bottom: -4px; }
          body.web.window #view-plugins .pm-mrow { flex: 1 1 100%; gap: 6px; }
          body.web.window #view-plugins .pm-minput { font-family: inherit; }
          body.web.window #view-plugins .pm-minput::placeholder { font-size: 13px; }
        }
        @media (max-height: 440px) {
          body.web.window #view-plugins > .pm-head { position: relative; inset: auto; }
          body.web.window #view-plugins { scroll-padding: 6px 6px calc(var(--tabbar) + 6px); }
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
    guard let session, command != .agents || session.pageIsRemote else { return }
    guard let webView, let page = webView.url, let target = session.pageURL,
          !session.pageIsLoading, !webView.isLoading,
          page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      model.setNotice("请等页面加载完成再试。")
      return
    }
    webView.magpieScript(Self.clickScript, arguments: ["selector": command.selector]) { [weak self, weak model, weak webView] result in
      guard let model, let webView, self?.webView === webView, session.pageURL == target else { return }
      if case .success(let value) = result, (value as? Bool) == true { return }
      if command.isPage {
        session.openWebView(command.rawValue)
      } else {
        model.setNotice(command == .back ? "当前没有可返回的页面。" : "此实例暂不支持该操作。")
      }
    }
  }
}
