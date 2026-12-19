import BackgroundTasks
import Combine
import Foundation
import UIKit

struct SnapshotSchedule: Codable, Equatable {
  enum Mode: String, Codable { case off, daily, interval }
  var mode: Mode = .off
  var hour: Int = 2
  var minute: Int = 0
  var interval: Int = 12

  func next(after date: Date, calendar: Calendar = .current) -> Date? {
    switch mode {
    case .off: return nil
    case .daily: return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    case .interval: return date.addingTimeInterval(TimeInterval(min(168, max(1, interval))) * 3600)
    }
  }
}

@MainActor
final class SnapshotCenter: ObservableObject {
  static let shared: SnapshotCenter = SnapshotCenter()
  private static let prefix: String = "magpie.vault."
  private let defaults: UserDefaults = .standard
  private let store: SnapshotStore = .live
  private let identifier: String? = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first { $0.hasSuffix(".backup") }
  private let test: Bool = ProcessInfo.processInfo.environment["MAGPIE_UI_TEST"] != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  private var automatic: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var registered: Bool = false
  @Published private(set) var running: String?
  @Published private(set) var message: String = ""
  @Published private(set) var schedulerMessage: String = ""
  @Published private(set) var repository: String = ""
  @Published private(set) var history: [BackupRemoteSnapshot] = []
  @Published private(set) var schedule: SnapshotSchedule = SnapshotSchedule()
  @Published private(set) var due: Date?
  @Published private(set) var last: Date?
  @Published private(set) var pending: Bool = false
  @Published private(set) var hasPrevious: Bool = false
  @Published private(set) var locked: Bool = false
  var active: Bool { !repository.isEmpty }
  var busy: Bool { running != nil }

  private init() {
    guard !test else { return }
    if let raw: Data = defaults.data(forKey: Self.prefix + "schedule"), let saved: SnapshotSchedule = try? JSONDecoder().decode(SnapshotSchedule.self, from: raw) { schedule = saved }
    due = defaults.object(forKey: Self.prefix + "due") as? Date
    last = defaults.object(forKey: Self.prefix + "last") as? Date
    message = defaults.string(forKey: Self.prefix + "result") ?? ""
    readState()
  }

  func readState() {
    guard !test else { return }
    do {
      repository = try SnapshotProfile.read()?.repository ?? ""
      locked = false
    } catch { locked = true; message = SnapshotFailure.locked.localizedDescription }
    pending = store.exists(store.pending)
    hasPrevious = store.exists(store.previous)
  }

  func start() {
    guard !test, !registered else { return }
    if due == nil { setDate(schedule.next(after: Date())) }
    guard let identifier else { submit(); return }
    registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      let job: Task<Void, Never> = Task { @MainActor in
        let ok: Bool = await SnapshotCenter.shared.runDue()
        task.setTaskCompleted(success: ok)
      }
      task.expirationHandler = { job.cancel() }
    }
    submit()
  }

  func configure(_ profile: SnapshotProfile) {
    guard !busy, !pending, !test else { return }
    do {
      try profile.save()
      reset()
      readState()
      report("已保存到本机钥匙串。首次备份时将创建专用私有仓库。")
    } catch { report(errorText(error)) }
  }

  func remove() {
    guard !busy, !test else { return }
    do {
      try SnapshotProfile.clear()
      reset()
      readState()
      report("已断开连接，GitHub 上的备份仍然保留。")
    } catch { report(errorText(error)) }
  }

  private func reset() {
    history = []
    last = nil
    defaults.removeObject(forKey: Self.prefix + "last")
    update(SnapshotSchedule())
  }

  func update(_ newValue: SnapshotSchedule) {
    guard !test, !busy else { return }
    schedule = newValue
    defaults.set(try? JSONEncoder().encode(schedule), forKey: Self.prefix + "schedule")
    setDate(schedule.next(after: Date()))
    submit()
  }

  private func setDate(_ date: Date?) {
    due = date
    defaults.set(date, forKey: Self.prefix + "due")
  }

  private func submit() {
    guard !test else { return }
    timer?.cancel()
    schedulerMessage = ""
    if let identifier, registered { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
    guard !pending, let date: Date = due, schedule.mode != .off else { return }
    if let identifier, registered {
      let request: BGProcessingTaskRequest = BGProcessingTaskRequest(identifier: identifier)
      request.requiresNetworkConnectivity = true
      request.requiresExternalPower = false
      request.earliestBeginDate = date
      do { try BGTaskScheduler.shared.submit(request) }
      catch { schedulerMessage = "系统暂未接受后台任务，打开 App 后会补做。" }
    } else {
      schedulerMessage = "此安装包无法注册后台任务，打开 App 后会补做。"
    }
    let delay: TimeInterval = max(2, min(604800, date.timeIntervalSinceNow))
    timer = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
      guard UIApplication.shared.applicationState == .active else { return }
      self?.foreground()
    }
  }

  func foreground() {
    guard !test, !busy else { return }
    readState()
    guard !pending, let date: Date = due else { return }
    guard date <= Date() else { submit(); return }
    guard automatic == nil else { return }
    automatic = Task {
      _ = await runDue()
      automatic = nil
    }
  }

  private func runDue() async -> Bool {
    guard !test, !pending, !busy, !Task.isCancelled, let date: Date = due, date <= Date(), schedule.mode != .off else {
      submit()
      return true
    }
    setDate(Date().addingTimeInterval(1800))
    submit()
    return await perform(.upload)
  }

  enum Action {
    case upload, list, restore(BackupRemoteSnapshot), cancel, undo

    var title: String {
      switch self {
      case .upload: return "正在加密并上传"
      case .list: return "正在获取历史备份"
      case .restore: return "正在下载并校验"
      case .cancel: return "正在取消恢复"
      case .undo: return "正在准备回退"
      }
    }
  }

  private func errorText(_ error: Error) -> String {
    if let remote: BackupRemoteError = error as? BackupRemoteError { return remote.localizedDescription }
    if let local: SnapshotFailure = error as? SnapshotFailure { return local.localizedDescription }
    if error is CancellationError || Task.isCancelled { return "操作已中止。" }
    return "未完成操作，请检查网络、可用空间及备份文件。"
  }

  private func report(_ text: String) {
    message = text
    defaults.set(text, forKey: Self.prefix + "result")
  }

  @discardableResult
  func perform(_ action: Action) async -> Bool {
    guard !test, !busy else { return false }
    running = action.title
    defer { running = nil; readState(); submit() }
    do {
      try Task.checkCancellation()
      switch action {
      case .cancel:
        try store.cancel()
        report("已取消恢复。")
      case .undo:
        try store.queuePrevious()
        report("下次完全重启时将恢复之前的本机数据。")
      case .upload, .restore, .list:
        guard !pending, let profile: SnapshotProfile = try SnapshotProfile.read() else { throw SnapshotFailure.locked }
        switch action {
        case .upload:
          let id: String = try await store.backup(using: profile)
          last = Date()
          defaults.set(last, forKey: Self.prefix + "last")
          setDate(schedule.next(after: Date()))
          history = []
          report("备份已上传 · \(id.prefix(8))")
        case .list:
          history = []
          history = try await profile.remote.snapshots()
          report(history.isEmpty ? "尚无可恢复的备份。" : "已获取 \(history.count) 份备份。")
        case .restore(let snapshot):
          try await store.restore(snapshot, using: profile)
          report("校验通过。请完全退出并重新打开 Magpie。")
        default: return false
        }
      }
      return true
    } catch {
      report(errorText(error))
      return false
    }
  }
}
