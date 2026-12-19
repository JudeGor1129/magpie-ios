import Foundation
import WebKit

struct WebsiteAccount: Decodable, Sendable, Equatable {
  let provider: String
  let id: String
  let label: String
  let localName: String

  var projection: [String: String] { ["provider": provider, "id": id, "label": label] }
  var identity: String { localName.components(separatedBy: " · ").first ?? "" }
  var title: String { (provider == "codex" ? "ChatGPT" : "ChatGPT API") + " · " + label }

  static func load(_ path: String, list: Bool) async -> [Self]? {
    await Task.detached(priority: .userInitiated) { () -> [Self]? in
      guard let response = path.withCString({ MagpieWebsiteAccounts($0, list ? 1 : 0) }) else { return nil }
      defer { MagpieFree(response) }
      return try? JSONDecoder().decode([Self].self, from: Data(bytes: response, count: strlen(response)))
    }.value
  }
}

struct UsageReading: Decodable {
  struct Window: Decodable {
    let label: String
    let used: Double
    let resetAt: Int64?
  }
  let windows: [Window]
  let credits: Double?
  let plan: String?
  let identity: String
  let workspace: String
  let conflict: Bool
  let updatedAt: Int64

  static let url = URL(string: "https://chatgpt.com/settings/usage")!
  static func official(_ url: URL?) -> Bool {
    guard let url, url.scheme == "https", url.host == "chatgpt.com", url.port == nil,
          url.user == nil, url.absoluteString.hasPrefix("https://chatgpt.com/"), url.fragment == nil else { return false }
    guard let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath else { return false }
    return ["/settings/usage", "/settings/usage/"].contains(path)
  }

  var projection: [String: Any]? {
    guard !conflict, windows.count <= 32, !windows.isEmpty || credits != nil,
          (946684800000..<4102444800000).contains(updatedAt) else { return nil }
    var rows: [[String: Any]] = []
    for w in windows {
      guard !w.label.isEmpty, w.label.utf16.count <= 72, !w.label.contains("@"),
            w.label.rangeOfCharacter(from: .controlCharacters) == nil, (0...100).contains(w.used) else { return nil }
      var row: [String: Any] = ["label": w.label, "used": w.used]
      if let reset = w.resetAt, (946684800000..<4102444800000).contains(reset) { row["resetAt"] = reset }
      rows.append(row)
    }
    var answer: [String: Any] = ["windows": rows, "updatedAt": updatedAt]
    if let credits, credits.isFinite, credits >= 0 { answer["credits"] = credits }
    if let plan, ["Plus", "Pro", "Team", "Business", "Enterprise", "Go", "Free", "Edu"].contains(plan) { answer["plan"] = plan }
    return answer
  }

  static let script = #"""
  if (location.origin !== 'https://chatgpt.com' || !/^\/settings\/usage\/?$/.test(location.pathname) || location.hash || document.querySelector('input[autocomplete="current-password"],form[action*="login"],iframe[src*="challenges.cloudflare.com"]')) return null
  const visible = e => e && e.getClientRects().length && !e.closest('[hidden],[aria-hidden=true]') && getComputedStyle(e).visibility !== 'hidden'
  const text = e => (e?.innerText || '').replace(/\s+/g,' ').trim()
  const scope = [...document.querySelectorAll('[role=dialog],main,[role=main],[data-testid="usage-page"]')].find(e => visible(e) && /用量|使用量|使用情况|用量限制|usage|利用状況/i.test(text(e)))
  if (!scope || [...scope.querySelectorAll('[aria-busy=true]')].some(visible) || !visible(scope)) return null
  const field = selector => {
    const values = [...new Set([...document.querySelectorAll(selector)].filter(visible).map(text).filter(s => s && s.length <= 160))]
    return values.length === 1 ? values[0] : ''
  }
  const email = field('[data-testid="account-email"],[data-testid="user-email"],[data-testid="profile-email"]')
  const workspace = field('[data-testid="workspace-name"],[data-testid="current-workspace"],[data-testid="workspace-switcher"]')
  const conflict = !!email && email.toLowerCase() !== expected.toLowerCase()
  const identity = email && !conflict ? 'matched' : ''
  const plan = field('[data-testid="plan-name"],[data-testid="subscription-plan"]').replace(/^ChatGPT\s+/i,'')
  const windows = []
  const labels = /^(?=.{1,72}$)(?=.*(?:限额|限制|额度|限額|額度|代码审查|程式碼審查|用量|上限|コードレビュー|\blimit\b|\bquota\b|\busage\b|code review|\bweekly\b|\bdaily\b))[\p{L}\p{N}\s·:：()（）–\/.+-]+$/iu
  const number = /(?:(剩余|剩餘|已使用|已用|残り|使用済み|remaining|used)\s*[:：]?\s*)?(\d{1,3}(?:\.\d+)?)\s*[%％]\s*(remaining|left|used|spent|剩余|剩餘|已使用|已用|使用済み)?/i
  const used = s => {
    if ((s.match(/[%％]/g)||[]).length !== 1) return null
    const m = number.exec(s)
    if (!m || /[\d.\-]$/.test(s.slice(0,m.index)) || +m[2]>100 || !!m[1]===!!m[3]) return null
    return /remaining|left|剩余|剩餘|残り/i.test(m[1]||m[3]) ? +(100-Number(m[2])).toFixed(6) : +m[2]
  }
  const nodes = [...scope.querySelectorAll('h1,h2,h3,h4,h5,p,div,span,strong,label,[role=heading]')].filter(visible)
  const consumed = new Set()
  let credits
  for(const node of nodes) {
    const name = text(node)
    if(!name || name.length > 72 || [...node.children].some(c => text(c)===name)) continue
    const credit = /^(?:credits remaining|remaining credits|credits left|剩余积分|剩餘點數|剩餘積分|残りのクレジット)$/i.test(name)
    if (!credit && !labels.test(name)) continue
    let box = node.parentElement
    for(let i=0; i<5 && box && scope.contains(box); i++,box=box.parentElement) {
      const s = text(box)
      if (s.length > 320 || consumed.has(box)) break
      if (credit) {
        const value = s.replace(name,'').trim().replace(/^[:：]\s*/, '')
        if (/^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/.test(value)) { credits = Number(value.replaceAll(',','')); break }
        continue
      }
      if (s.indexOf(name) !== 0) break
      const amount = used(s.slice(name.length))
      if (amount === null) continue
      const row = {label:name,used:amount}
      const clock = [...box.querySelectorAll('time[datetime],[data-reset-at]')].filter(visible)
      if (clock.length===1 && /重置|重設|resets?|リセット/i.test(s)) {
        const date = clock[0].dateTime || clock[0].dataset.resetAt
        const ms = /^\d{10}$/.test(date) ? Number(date)*1000 : /^\d{13}$/.test(date) ? Number(date) : /^\d{4}-\d\d-\d\dT.*(?:Z|[+-]\d\d:\d\d)$/.test(date) ? Date.parse(date) : NaN
        if (Number.isSafeInteger(ms)) row.resetAt=ms
      }
      consumed.add(box)
      windows.push(row)
      break
    }
  }
  if (!windows.length && credits===undefined) return null
  return JSON.stringify({identity,workspace,conflict,plan,windows,credits,updatedAt:Date.now()})
  """#
}
