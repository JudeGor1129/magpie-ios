import Foundation
import SwiftUI
import WebKit

enum NativeUsagePeriod: String, CaseIterable, Decodable {
  case today
  case week = "7d"
  case month = "30d"

  var title: String {
    switch self {
    case .today: return "今日"
    case .week: return "近7日"
    case .month: return "近30日"
    }
  }
}

struct NativeUsageSnapshot: Decodable {
  struct Model: Decodable {
    let name: String?
    let model: String?
    let calls: Int
  }

  struct Rank: Equatable {
    let name: String
    let calls: Int
  }

  let period: NativeUsagePeriod
  let calls: Int
  let errors: Int
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int
  let cacheUnknown: Int?
  private let models: [Model]?

  private enum CodingKeys: String, CodingKey {
    case period, calls, errors, input, output, models
    case cacheRead = "cache_read"
    case cacheWrite = "cache_write"
    case cacheUnknown = "cache_unknown"
  }

  static func decode(_ json: String, for period: NativeUsagePeriod) throws -> NativeUsageSnapshot {
    let value: NativeUsageSnapshot = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
    let counts: [Int] = [value.calls, value.errors, value.input, value.output, value.cacheRead, value.cacheWrite, value.cacheUnknown ?? 0]
    guard value.period == period, value.errors <= value.calls,
          counts.allSatisfy({ (count: Int) in (0...9_007_199_254_740_991).contains(count) }) else {
      throw NativeUsageError.invalidResponse
    }
    return value
  }

  var isEmpty: Bool {
    calls == 0 && input == 0 && output == 0 && cacheRead == 0 && cacheWrite == 0
  }

  var hitRate: Double? {
    let known: Int = input + cacheRead + cacheWrite - (cacheUnknown ?? 0)
    guard known > 0, known >= cacheRead else { return nil }
    return Double(cacheRead) / Double(known)
  }

  var ranking: [Rank] {
    guard let models: [Model] = models, models.count <= 512 else { return [] }
    var totals: [String: Int] = [:]
    var remaining: Int = calls
    for row: Model in models where row.calls > 0 {
      let name: String = row.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let label: String = name.isEmpty ? row.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : name
      guard !label.isEmpty, label.utf8.count <= 256, label.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
      guard row.calls <= remaining else { return [] }
      remaining -= row.calls
      totals[label, default: 0] += row.calls
    }
    let rows: [Rank] = totals.map { (pair: Dictionary<String, Int>.Element) in
      Rank(name: pair.key, calls: pair.value)
    }
    return Array(rows.sorted { (a: Rank, b: Rank) in
      a.calls == b.calls ? a.name < b.name : a.calls > b.calls
    }.prefix(3))
  }
}

enum NativeUsageError: Error {
  case invalidResponse
}

struct NativeUsageEndpoint: Equatable {
  let base: String

  init?(_ url: URL?) {
    guard let url: URL = url, let scheme: String = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host: String = url.host?.lowercased(), !host.isEmpty,
          url.user == nil, url.password == nil else { return nil }
    var components: URLComponents = URLComponents()
    components.scheme = scheme
    components.host = host
    if let port: Int = url.port, port != (scheme == "https" ? 443 : 80) {
      guard (1...65535).contains(port) else { return nil }
      components.port = port
    }
    var path: String = url.path(percentEncoded: true)
    if path.hasSuffix("/") { path.removeLast() }
    guard !path.contains("//"), !path.hasSuffix("/") else { return nil }
    components.percentEncodedPath = path
    guard let base: String = components.string else { return nil }
    self.base = base
  }

  static let script: String = """
  const target = new URL(base)
  const prefix = target.pathname === '/' ? '' : target.pathname
  const current = () => location.origin === target.origin &&
    (location.pathname === prefix || location.pathname === prefix + '/') &&
    document.body?.matches('body.web.window')
  if (!current()) return null
  target.pathname = prefix + '/api/usage'
  target.searchParams.set('period', period)
  target.searchParams.set('tz', zone)
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 20000)
  try {
    const response = await fetch(target.href, {
      method: 'GET', mode: 'same-origin', redirect: 'error', cache: 'no-store',
      referrerPolicy: 'no-referrer', signal: controller.signal
    })
    if (!response.ok || response.redirected || response.url !== target.href ||
        !response.headers.get('Content-Type')?.toLowerCase().startsWith('application/json')) return null
    const data = await response.json()
    if (!current() || data?.period !== period) return null
    const result = {period}
    for (const field of ['calls', 'errors', 'input', 'output', 'cache_read', 'cache_write', 'cache_unknown']) {
      const count = data[field]
      if (field === 'cache_unknown' && count === undefined) continue
      if (!Number.isSafeInteger(count) || count < 0) return null
      result[field] = count
    }
    const label = text => typeof text === 'string' && text.length <= 256 ? text : null
    if (Array.isArray(data.models) && data.models.length <= 512) {
      result.models = data.models.filter(row => Number.isSafeInteger(row?.calls) && row.calls > 0)
        .map(row => ({name: label(row.name), model: label(row.model), calls: row.calls}))
    }
    return JSON.stringify(result)
  } finally {
    clearTimeout(timer)
  }
  """
}

@MainActor
struct NativeUsageSummary: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var session: NativePageSession
  @ObservedObject var controls: NativePageControls
  let showDetails: () -> Void
  @Environment(\.dismiss) private var dismiss: DismissAction
  @Environment(\.scenePhase) private var phase: ScenePhase
  @State private var period: NativeUsagePeriod = .today
  @State private var result: Result<NativeUsageSnapshot, Error>?
  @State private var owner: Request?
  @State private var ticket: UUID = UUID()

  private struct Request: Equatable {
    let endpoint: NativeUsageEndpoint
    let store: UUID?
    let web: ObjectIdentifier
    let revision: Int
    let period: NativeUsagePeriod
    let zone: String
  }

  private var request: Request? {
    guard phase == .active, model.appActivity == .foreground, !session.pageIsLoading,
          let web: WKWebView = controls.webView, !web.isLoading,
          let endpoint: NativeUsageEndpoint = NativeUsageEndpoint(session.pageURL),
          endpoint == NativeUsageEndpoint(web.url),
          web.configuration.websiteDataStore.identifier == (session.pageDataStoreIdentifier ?? WKWebsiteDataStore.default().identifier),
          session.pageIsRemote == (session.pageDataStoreIdentifier != nil) else { return nil }
    return Request(endpoint: endpoint, store: session.pageDataStoreIdentifier, web: ObjectIdentifier(web),
      revision: session.pageReloadRevision, period: period, zone: TimeZone.current.identifier)
  }

  private func load() async {
    let id: UUID = UUID()
    ticket = id
    owner = request
    result = nil
    guard let key: Request = owner, let web: WKWebView = controls.webView else { return }
    let next: Result<NativeUsageSnapshot, Error>
    do {
      let arguments: [String: Any] = ["base": key.endpoint.base, "period": key.period.rawValue, "zone": key.zone]
      let raw: Any? = try await web.magpieScript(NativeUsageEndpoint.script, arguments: arguments)
      guard let json: String = raw as? String else { throw NativeUsageError.invalidResponse }
      next = .success(try NativeUsageSnapshot.decode(json, for: key.period))
    } catch {
      next = .failure(NativeUsageError.invalidResponse)
    }
    guard !Task.isCancelled, ticket == id, key == request, controls.webView === web else { return }
    result = next
  }

  var body: some View {
    NavigationStack {
      List {
        Picker("周期", selection: $period) {
          ForEach(NativeUsagePeriod.allCases, id: \.self) { (item: NativeUsagePeriod) in
            Text(item.title).tag(item)
          }
        }
        .pickerStyle(.segmented)
        .listRowBackground(NativePalette.background)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("magpie.usage.period")
        if let key: Request = request, owner == key, let result: Result<NativeUsageSnapshot, Error> = result {
          switch result {
          case .success(let value): statistics(value)
          case .failure: failure
          }
        } else if request == nil && !session.pageIsLoading && phase == .active {
          failure
        } else {
          ProgressView("正在读取用量")
            .frame(maxWidth: .infinity)
            .padding()
            .listRowBackground(NativePalette.card)
        }
        Section {
          Button(action: showDetails) {
            Label("查看完整用量页", systemImage: "chart.bar.xaxis")
          }
          .accessibilityIdentifier("magpie.usage.details")
          .listRowBackground(NativePalette.card)
        }
      }
      .magpiePage()
      .navigationTitle("用量速览")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
            .accessibilityIdentifier("magpie.usage.dismiss")
        }
      }
      .task(id: request) { await load() }
      .refreshable { await load() }
      .onDisappear { ticket = UUID() }
    }
  }

  private var failure: some View {
    ContentUnavailableView {
      Label("无法读取用量", systemImage: "exclamationmark.triangle")
    } description: {
      Text("请确认当前实例已连接并登录。")
    } actions: {
      Button("重试") { Task { await load() } }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("magpie.usage.retry")
    }
    .listRowBackground(NativePalette.card)
  }

  @ViewBuilder
  private func statistics(_ value: NativeUsageSnapshot) -> some View {
    Section(session.instanceLabel) {
      HStack {
        metric("调用", value.calls, "magpie.usage.calls")
        metric("错误", value.errors, "magpie.usage.errors")
      }
      .accessibilityElement(children: .contain)
      if value.isEmpty {
        Label("此时段暂无用量", systemImage: "chart.bar")
          .foregroundStyle(.secondary)
      }
    }
    .listRowBackground(NativePalette.card)
    Section("Token") {
      HStack {
        metric("输入", value.input, "magpie.usage.input")
        metric("输出", value.output, "magpie.usage.output")
      }
      HStack {
        metric("缓存读取", value.cacheRead, "magpie.usage.read")
        metric("缓存写入", value.cacheWrite, "magpie.usage.write")
      }
      if let rate: Double = value.hitRate {
        LabeledContent("缓存命中率", value: rate.formatted(.percent.precision(.fractionLength(0...2))))
      }
    }
    .listRowBackground(NativePalette.card)
    let ranks: [NativeUsageSnapshot.Rank] = value.ranking
    if !ranks.isEmpty {
      Section("模型调用排行") {
        ForEach(ranks, id: \.name) { (rank: NativeUsageSnapshot.Rank) in
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(verbatim: rank.name).lineLimit(2)
              Spacer()
              Text("\(rank.calls.formatted()) 次").monospacedDigit().foregroundStyle(.secondary)
            }
            ProgressView(value: Double(rank.calls), total: Double(value.calls))
              .accessibilityHidden(true)
          }
          .accessibilityElement(children: .combine)
        }
      }
      .listRowBackground(NativePalette.card)
    }
  }

  private func metric(_ label: String, _ count: Int, _ id: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
      Text(count.formatted())
        .font(.title3.weight(.semibold)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.55)
        .accessibilityLabel(label)
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier(id)
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
