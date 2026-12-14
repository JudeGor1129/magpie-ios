import BackgroundTasks
import Combine
import SwiftUI
import UIKit

struct NativeGatewayProgress: Equatable {
  let total: Int
  private(set) var pending: Int
  var finished: Int { total - pending }

  init?(count: Int) {
    guard count > 0 else { return nil }
    total = count
    pending = count
  }

  mutating func observe(_ value: Int) {
    pending = max(0, min(pending, value))
  }
}

@MainActor
final class NativeGatewayContinuation: ObservableObject {
  @Published private(set) var status: String = "空闲时不会创建系统 Live Activity。"
  @Published private(set) var batch: NativeGatewayProgress?
  @Published private(set) var accepted: Bool = false
  @Published private(set) var allowsSystemTask: Bool = false
  var onAcceptanceChange: ((Bool) -> Void)?
  private var task: BGTask?
  @Published private(set) var pendingRequests: Int = 0

  func refreshPending() {
    let count: Int = max(0, Int(MagpieGatewayPending()))
    if pendingRequests != count { pendingRequests = count }
    if #available(iOS 26.0, *), identifier != nil { update() }
  }

  func reportLimitedTimeEnded() {
    guard identifier == nil else { return }
    status = "系统给本次任务的额外时间已用完。网关仍按实际请求计数。"
  }
  private var identifier: String?
  private var featureEnabled: Bool = false
  private var isForeground: Bool = false
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    NativeBackgroundSupport.migrateDefaults(defaults)
    self.defaults = defaults
    allowsSystemTask = defaults.object(forKey: "magpie.background.gateway") as? Bool ?? false
  }

  func configure(enabled: Bool, foreground: Bool) {
    featureEnabled = enabled
    isForeground = enabled && foreground
    let count: Int = enabled ? Int(MagpieGatewayPending()) : 0
    if pendingRequests != count { pendingRequests = count }
    if !enabled {
      if identifier != nil {
        finish(success: false, message: "后台继续处理已关闭。")
      } else {
        status = "本机服务未运行或后台处理已关闭。"
      }
    } else if identifier == nil {
      status = allowsSystemTask ? "当前请求可手动提交给系统继续处理。" : "系统锁屏任务已关闭；空闲时不会创建 Live Activity。"
    }
  }

  func setAllowsSystemTask(_ value: Bool) {
    guard allowsSystemTask != value else { return }
    allowsSystemTask = value
    defaults.set(value, forKey: "magpie.background.gateway")
    if !value, identifier != nil {
      finish(success: false, message: "系统锁屏任务已关闭。")
    } else {
      status = value ? "已允许；点按按钮可提交当前模型请求。" : "系统锁屏任务已关闭；空闲时不会创建 Live Activity。"
    }
  }

  var canRequestContinuation: Bool {
    allowsSystemTask && featureEnabled && isForeground && identifier == nil && MagpieGatewayPending() > 0
  }

  func requestContinuation() {
    guard featureEnabled, isForeground, identifier == nil else { return }
    guard #available(iOS 26.0, *) else {
      status = "此系统不支持持续处理；iOS 17–25 仅可尝试有限后台时间。"
      return
    }
    guard allowsSystemTask else {
      status = "系统锁屏任务已关闭；不会创建 Live Activity。"
      return
    }
    guard NativeLifecyclePolicy.shouldStartGatewayContinuation(
      userRequested: true,
      systemTaskAllowed: allowsSystemTask,
      hasPendingGatewayWork: MagpieGatewayPending() > 0
    ) else {
      status = "当前没有正在处理的本机模型请求。"
      return
    }
    let total: Int = Int(MagpieGatewayBeginBatch())
    guard let snapshot = NativeGatewayProgress(count: total) else {
      MagpieGatewayEndBatch()
      status = "当前没有正在处理的本机模型请求。"
      return
    }
    start(snapshot)
  }

  @available(iOS 26.0, *)
  private func start(_ snapshot: NativeGatewayProgress) {
    guard UIApplication.shared.applicationState != .background,
          let bundle: String = Bundle.main.bundleIdentifier else { MagpieGatewayEndBatch(); return }
    let name: String = bundle + ".gateway." + UUID().uuidString
    identifier = name
    batch = snapshot
    status = "正在向 iOS 提交当前请求…"
    let scheduler: BGTaskScheduler = .shared
    let registered: Bool = scheduler.register(forTaskWithIdentifier: name, using: .main) { [weak self] incoming in
      Task { @MainActor [weak self] in
        guard let self, let continued = incoming as? BGContinuedProcessingTask, self.identifier == name else {
          incoming.setTaskCompleted(success: false)
          return
        }
        self.receive(continued, name: name)
      }
    }
    guard registered else {
      finish(success: false, message: "iOS 未注册本次持续处理任务。")
      return
    }
    let request: BGContinuedProcessingTaskRequest = BGContinuedProcessingTaskRequest(identifier: name, title: "Magpie 正在处理模型请求", subtitle: "待完成 \(snapshot.total) 个请求")
    request.strategy = .queue
    do {
      try scheduler.submit(request)
    } catch {
      finish(success: false, message: "iOS 未接受持续处理请求：\(error.localizedDescription)")
      return
    }
    refreshPending()
  }

  @available(iOS 26.0, *)
  private func receive(_ work: BGContinuedProcessingTask, name: String) {
    guard batch != nil, task == nil else {
      work.setTaskCompleted(success: false)
      return
    }
    task = work
    work.expirationHandler = { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.identifier == name else { return }
        self.finish(success: false, message: "iOS 已结束持续处理；返回前台可检查剩余请求。")
      }
    }
    work.progress.totalUnitCount = Int64(batch?.total ?? 0)
    work.progress.completedUnitCount = Int64(batch?.finished ?? 0)
    accepted = true
    onAcceptanceChange?(true)
    status = "iOS 已接收当前请求，可以锁屏；系统可能提前结束。"
    update()
  }

  @available(iOS 26.0, *)
  private func update() {
    guard var snapshot = batch else { return }
    snapshot.observe(Int(MagpieGatewayBatchPending()))
    if snapshot != batch {
      batch = snapshot
      if let continued = task as? BGContinuedProcessingTask {
        continued.progress.completedUnitCount = Int64(snapshot.finished)
        continued.updateTitle("Magpie 正在处理模型请求", subtitle: "已完成 \(snapshot.finished) / \(snapshot.total) 个请求")
      }
    }
    if snapshot.pending == 0 {
      finish(success: true, message: "本批模型请求已完成。")
    }
  }

  private func finish(success: Bool, message: String) {
    guard let name = identifier else { return }
    identifier = nil
    if let activeTask = task {
      activeTask.expirationHandler = nil
      activeTask.setTaskCompleted(success: success)
    } else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: name)
    }
    task = nil
    MagpieGatewayEndBatch()
    batch = nil
    accepted = false
    onAcceptanceChange?(false)
    status = message
  }
}

struct NativeGatewayContinuationRow: View {
  @ObservedObject var continuation: NativeGatewayContinuation
  let enabled: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      LabeledContent("进行中的网关请求", value: String(continuation.pendingRequests))
        .accessibilityIdentifier("magpie.settings.pendingRequests")
      Toggle("允许按需创建系统锁屏任务", isOn: Binding(get: { continuation.allowsSystemTask }, set: continuation.setAllowsSystemTask))
        .disabled(!enabled)
        .accessibilityIdentifier("magpie.settings.autoGatewayContinuation")
      if #available(iOS 26.0, *) {
        Button(action: continuation.requestContinuation) {
          Label("让当前模型请求继续运行", systemImage: "lock.iphone")
        }
        .disabled(!enabled || !continuation.canRequestContinuation)
        .accessibilityIdentifier("magpie.settings.startGatewayContinuation")
      }
      if let batch = continuation.batch {
        HStack {
          Label("锁屏处理", systemImage: "lock.iphone")
          Spacer()
          Text("\(batch.finished) / \(batch.total)").monospacedDigit().foregroundStyle(.secondary)
        }
        ProgressView(value: Double(batch.finished), total: Double(batch.total))
      }
      if !continuation.status.isEmpty {
        Text(continuation.status).font(.footnote).accessibilityIdentifier("magpie.settings.continueStatus")
      }
      Text("iOS 26 仅在你允许并点按按钮后提交当前请求；系统 Live Activity 会出现在灵动岛，系统可能拒绝或提前结束。空闲时不创建任务。iOS 17–25 仅能尝试有限后台时间。")
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }
}
