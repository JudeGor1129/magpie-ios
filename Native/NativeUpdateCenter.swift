import Combine
import Foundation

@MainActor
final class NativeUpdateCenter: ObservableObject {
  enum Status: Equatable {
    case idle
    case checking
    case checked
    case cancelled
    case failed(String)
  }

  enum PromptChoice {
    case close, skipVersion, disableAutomatic
  }

  struct Prompt: Identifiable {
    let id: UUID = UUID()
    let release: NativeUpdateRelease
    let automatic: Bool
  }

  private static let skippedTags: String = "magpie.updates.skippedTags"
  private static let preference: String = "magpie.updates.automatic"
  private static let lastAttempt: String = "magpie.updates.lastAttempt"
  private static let lastSuccess: String = "magpie.updates.lastSuccess"

  let currentVersion: String
  let isUITest: Bool
  @Published private(set) var automatic: Bool
  @Published private(set) var status: Status = .idle
  @Published private(set) var releases: [NativeUpdateRelease] = []
  @Published private(set) var prompt: Prompt?
  private(set) var checkTask: Task<Void, Never>?
  private let client: NativeUpdateClient
  private let defaults: UserDefaults
  private var automaticRequest: Bool = false
  private var requestID: UUID?

  init(
    currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
    isUITest: Bool = ProcessInfo.processInfo.environment["MAGPIE_UI_TEST"] != nil,
    defaults: UserDefaults = .standard,
    client: NativeUpdateClient = NativeUpdateClient()
  ) {
    self.currentVersion = currentVersion
    self.isUITest = isUITest
    self.defaults = defaults
    self.client = client
    automatic = !isUITest && defaults.bool(forKey: Self.preference)
  }

  deinit {
    checkTask?.cancel()
  }

  func setAutomatic(_ enabled: Bool) {
    guard !isUITest else { return }
    automatic = enabled
    defaults.set(enabled, forKey: Self.preference)
    if enabled {
      checkIfNeeded()
    } else {
      if automaticRequest { cancel() }
      if prompt?.automatic == true { prompt = nil }
    }
  }

  func checkIfNeeded() {
    guard automatic, !isUITest, checkTask == nil, prompt == nil,
          !recent(Self.lastAttempt, interval: 15 * 60),
          !recent(Self.lastSuccess, interval: 6 * 60 * 60) else { return }
    start(automatic: true)
  }

  private func recent(_ key: String, interval: TimeInterval) -> Bool {
    guard let date: Date = defaults.object(forKey: key) as? Date else { return false }
    let elapsed: TimeInterval = Date().timeIntervalSince(date)
    return elapsed >= 0 && elapsed < interval
  }

  func checkManually() {
    guard !isUITest, checkTask == nil else { return }
    start(automatic: false)
  }

  func cancel() {
    guard let task: Task<Void, Never> = checkTask else { return }
    requestID = nil
    task.cancel()
    checkTask = nil
    status = .cancelled
  }

  func dismiss(_ item: Prompt, choice: PromptChoice = .close) {
    guard item.id == prompt?.id else { return }
    prompt = nil
    switch choice {
    case .close: break
    case .disableAutomatic: setAutomatic(false)
    case .skipVersion:
      var tags: [String] = defaults.stringArray(forKey: Self.skippedTags) ?? []
      guard !hasSkipped(item.release.version) else { return }
      tags.append(item.release.tag)
      defaults.set(tags, forKey: Self.skippedTags)
    }
  }

  private func hasSkipped(_ version: NativeUpdateVersion) -> Bool {
    let tags: [String] = defaults.stringArray(forKey: Self.skippedTags) ?? []
    return tags.contains { NativeUpdateVersion($0) == version }
  }

  private func start(automatic: Bool) {
    prompt = nil
    releases = []
    guard let current: NativeUpdateVersion = NativeUpdateVersion(currentVersion) else {
      status = .failed(NativeUpdateError.invalidVersion.localizedDescription)
      return
    }
    let id: UUID = UUID()
    requestID = id
    automaticRequest = automatic
    status = .checking
    defaults.set(Date(), forKey: Self.lastAttempt)
    checkTask = Task { [weak self, client] in
      do {
        let result: [NativeUpdateRelease] = try await client.releases(after: current)
        try Task.checkCancellation()
        guard let self, self.requestID == id else { return }
        self.checkTask = nil
        self.requestID = nil
        self.defaults.set(Date(), forKey: Self.lastSuccess)
        self.releases = result
        self.status = .checked
        if let release: NativeUpdateRelease = result.first(where: { !automatic || !$0.isPrerelease }),
           !automatic || !self.hasSkipped(release.version) {
          self.prompt = Prompt(release: release, automatic: automatic)
        }
      } catch {
        guard let self, self.requestID == id else { return }
        self.checkTask = nil
        self.requestID = nil
        self.status = Self.failure(error)
      }
    }
  }

  private static func failure(_ error: Error) -> Status {
    if error is CancellationError || Task.isCancelled { return .cancelled }
    if let network: URLError = error as? URLError {
      switch network.code {
      case .cancelled: return .cancelled
      case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
        return .failed("网络不可用，请联网后重试。")
      case .timedOut: return .failed("检查更新超时，请稍后重试。")
      default: break
      }
    }
    if let problem: NativeUpdateError = error as? NativeUpdateError { return .failed(problem.localizedDescription) }
    return .failed("无法连接 GitHub，请检查网络后重试。")
  }
}
