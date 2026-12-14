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
  @Published private(set) var status: String = ""
  @Published private(set) var batch: NativeGatewayProgress?
  @Published private(set) var accepted: Bool = false
  @Published private(set) var automatic: Bool = true
  private var task: BGTask?
  private var monitor: Task<Void, Never>?
  private var watcher: Task<Void, Never>?
  private var identifier: String?
  private var featureEnabled: Bool = false
  private var isForeground: Bool = false
  private var retryBlockedUntilIdle: Bool = false
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    NativeBackgroundSupport.migrateDefaults(defaults)
    self.defaults = defaults
    automatic = defaults.object(forKey: "magpie.background.gateway") as? Bool ?? true
  }

  func configure(enabled: Bool, foreground: Bool) {
    let wasEnabled: Bool = featureEnabled
    if #available(iOS 26.0, *), enabled, automatic, identifier == nil, !retryBlockedUntilIdle, isForeground, !foreground,
       UIApplication.shared.applicationState != .background, MagpieGatewayPending() > 0 {
      start()
    }
    featureEnabled = enabled
    isForeground = enabled && foreground
    if !enabled {
      stopWatching()
      retryBlockedUntilIdle = false
      if identifier != nil {
        finish(success: false, message: "后台继续处理已关闭。")
      } else {
        status = "本机服务未运行或后台保活已关闭。"
      }
      return
    }
    if !wasEnabled {
      retryBlockedUntilIdle = false
      if automatic && identifier == nil { status = "自动监测已开启，等待本机模型请求。" }
    }
    if isForeground {
      startWatching()
    } else {
      stopWatching()
    }
  }

  func setAutomatic(_ value: Bool) {
    guard automatic != value else { return }
    automatic = value
    defaults.set(value, forKey: "magpie.background.gateway")
    if value {
      retryBlockedUntilIdle = false
      status = featureEnabled ? "自动监测已开启，等待本机模型请求。" : "自动锁屏处理已启用，等待本机服务运行。"
      if featureEnabled && isForeground { startWatching() }
    } else {
      stopWatching()
      if identifier != nil {
        finish(success: false, message: "自动锁屏处理已暂停。")
      } else {
        status = "自动锁屏处理已暂停。"
      }
    }
  }

  private func startWatching() {
    guard automatic, watcher == nil else { return }
    if identifier == nil && (status.isEmpty || status == "自动锁屏处理已暂停。" || status == "本机服务未运行或后台保活已关闭。") {
      status = "自动监测已开启，等待本机模型请求。"
    }
    watcher = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self, self.featureEnabled, self.isForeground else { return }
        if #available(iOS 26.0, *), self.automatic {
          let pending: Int = Int(MagpieGatewayPending())
          if pending == 0 {
            self.retryBlockedUntilIdle = false
          } else if self.identifier == nil && !self.retryBlockedUntilIdle {
            self.start()
          }
        }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }

  private func stopWatching() {
    watcher?.cancel()
    watcher = nil
  }

  @available(iOS 26.0, *)
  private func start() {
    guard automatic, featureEnabled, isForeground, identifier == nil,
          UIApplication.shared.applicationState != .background,
          let bundle: String = Bundle.main.bundleIdentifier else { return }
    guard let snapshot: NativeGatewayProgress = NativeGatewayProgress(count: Int(MagpieGatewayBeginBatch())) else {
      status = "当前没有正在处理的模型请求。"
      return
    }
    let name: String = bundle + ".gateway." + UUID().uuidString
    identifier = name
    batch = snapshot
    status = "正在申请后台处理时间…"
    let scheduler: BGTaskScheduler = BGTaskScheduler.shared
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
      finish(success: false, message: "iOS 未注册后台任务 \(name)，请检查 Info.plist 任务标识符。", blockRetry: true)
      return
    }
    let request: BGContinuedProcessingTaskRequest = BGContinuedProcessingTaskRequest(identifier: name, title: "Magpie 正在处理模型请求", subtitle: "待完成 \(snapshot.total) 个请求")
    request.strategy = .queue
    do {
      try scheduler.submit(request)
    } catch {
      finish(success: false, message: "iOS 暂时未接收后台处理：\(error.localizedDescription)。保持 App 在前台重试。", blockRetry: true)
      return
    }
    monitor = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self, self.identifier == name else { return }
        self.update()
        if self.identifier == name, self.task == nil {
          self.status = "已提交，等待 iOS 调度；获准后可锁屏。"
        }
      }
    }
  }

  @available(iOS 26.0, *)
  private func receive(_ work: BGContinuedProcessingTask, name: String) {
    guard let batch, task == nil else {
      work.setTaskCompleted(success: false)
      return
    }
    task = work
    work.expirationHandler = { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.identifier == name else { return }
        self.finish(success: false, message: "系统已结束后台处理，返回前台可查看剩余请求。", blockRetry: true)
      }
    }
    work.progress.totalUnitCount = Int64(batch.total)
    work.progress.completedUnitCount = Int64(batch.finished)
    accepted = true
    status = "已获准继续当前请求，现在可以锁屏。"
    update()
  }

  @available(iOS 26.0, *)
  private func update() {
    guard var snapshot: NativeGatewayProgress = batch else { return }
    snapshot.observe(Int(MagpieGatewayBatchPending()))
    if snapshot != batch {
      batch = snapshot
      if let continued = task as? BGContinuedProcessingTask {
        continued.progress.completedUnitCount = Int64(snapshot.finished)
        continued.updateTitle("Magpie 正在处理模型请求", subtitle: "已结束 \(snapshot.finished) / \(snapshot.total) 个请求")
      }
    }
    if snapshot.pending == 0 {
      finish(success: true, message: "这批请求已结束。")
    }
  }

  private func finish(success: Bool, message: String, blockRetry: Bool = false) {
    guard let name: String = identifier else { return }
    identifier = nil
    if blockRetry { retryBlockedUntilIdle = true }
    monitor?.cancel()
    monitor = nil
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
    status = message
  }
}

struct NativeGatewayContinuationRow: View {
  @ObservedObject var continuation: NativeGatewayContinuation
  let enabled: Bool

  var body: some View {
    if #available(iOS 26.0, *) {
      VStack(alignment: .leading, spacing: 8) {
        Toggle("自动锁屏处理", isOn: Binding(get: { continuation.automatic }, set: continuation.setAutomatic))
          .disabled(!enabled)
          .accessibilityIdentifier("magpie.settings.autoGatewayContinuation")
        if let batch: NativeGatewayProgress = continuation.batch {
          HStack {
            Label("锁屏处理", systemImage: "lock.iphone")
            Spacer()
            Text("\(batch.finished) / \(batch.total)")
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          ProgressView(value: Double(batch.finished), total: Double(batch.total))
        }
        if !continuation.status.isEmpty {
          Text(continuation.status)
            .font(.footnote)
            .accessibilityIdentifier("magpie.settings.continueStatus")
        }
        Text("前台自动监测本机模型请求。iOS 26 获准后可锁屏继续；系统可能提前结束。较早版本仅能获得有限后台处理时间。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }
}
