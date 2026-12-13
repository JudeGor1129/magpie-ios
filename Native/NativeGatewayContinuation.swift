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
  private var task: BGTask?
  private var monitor: Task<Void, Never>?
  private var identifier: String?

  func start() {
    guard #available(iOS 26.0, *), identifier == nil, UIApplication.shared.applicationState == .active,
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
      finish(success: false, message: "系统未注册该任务，请保持 App 在前台。")
      return
    }
    let request: BGContinuedProcessingTaskRequest = BGContinuedProcessingTaskRequest(identifier: name, title: "Magpie 正在处理模型请求", subtitle: "待完成 \(snapshot.total) 个请求")
    request.strategy = .fail
    do {
      try scheduler.submit(request)
    } catch {
      finish(success: false, message: "系统暂未批准后台处理，保持前台可继续。")
      return
    }
    monitor = Task { @MainActor [weak self] in
      var ticks: Int = 0
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled, let self, self.identifier == name else { return }
        ticks += 1
        self.update()
        if ticks >= 15, self.identifier == name, self.task == nil {
          self.finish(success: false, message: "系统尚未启动本次任务，请在前台继续。")
          return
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
        self.finish(success: false, message: "系统已结束后台处理，返回前台可查看剩余请求。")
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

  func stop() {
    guard identifier != nil else { return }
    finish(success: false, message: "已结束后台处理。")
  }

  private func finish(success: Bool, message: String) {
    guard let name: String = identifier else { return }
    identifier = nil
    monitor?.cancel()
    monitor = nil
    if let task {
      task.expirationHandler = nil
      task.setTaskCompleted(success: success)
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
        if let batch: NativeGatewayProgress = continuation.batch {
          HStack {
            Label("锁屏处理", systemImage: "lock.iphone")
            Spacer()
            Text("\(batch.finished) / \(batch.total)")
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          ProgressView(value: Double(batch.finished), total: Double(batch.total))
          Button("结束后台处理") { continuation.stop() }
            .buttonStyle(.borderless)
        } else {
          Button {
            continuation.start()
          } label: {
            Label("锁屏继续当前请求", systemImage: "lock.iphone")
          }
          .buttonStyle(.borderless)
          .disabled(!enabled)
          .accessibilityIdentifier("magpie.settings.continueGateway")
        }
        if !continuation.status.isEmpty {
          Text(continuation.status)
            .font(.footnote)
            .accessibilityIdentifier("magpie.settings.continueStatus")
        }
        Text("有模型请求在处理时，锁屏前点按并等待 iOS 批准。系统可提前结束，后续新请求不计入本批。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }
}
