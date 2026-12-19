import SwiftUI

@main
@MainActor
struct MagpieNativeApp: App {
  @State private var restoreBlocked: Bool

  init() {
    NativePalette.installTabDefaults()
    let environment: [String: String] = ProcessInfo.processInfo.environment
    var blocked: Bool = false
    if environment["XCTestConfigurationFilePath"] == nil && environment["MAGPIE_UI_TEST"] == nil {
      do { try SnapshotStore.live.install() } catch { blocked = true }
      SnapshotCenter.shared.start()
    }
    _restoreBlocked = State(initialValue: blocked)
  }

  var body: some Scene {
    WindowGroup {
      if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil && ProcessInfo.processInfo.environment["MAGPIE_UI_TEST"] == nil {
        Color.clear
      } else if restoreBlocked {
        NativeUnavailableView {
          Label("恢复尚未完成", systemImage: "lock.shield")
        } description: {
          Text("本机服务已暂停启动。请解锁设备、检查剩余空间后重试。")
        } actions: {
          Button("重试恢复") {
            do {
              try SnapshotStore.live.install()
              SnapshotCenter.shared.readState()
              restoreBlocked = false
            } catch { restoreBlocked = true }
          }
          if SnapshotStore.live.canCancel {
            Button("取消并使用原数据", role: .destructive) {
              do {
                try SnapshotStore.live.cancel()
                SnapshotCenter.shared.readState()
                restoreBlocked = false
              } catch { restoreBlocked = true }
            }
          }
        }
      } else {
        NativeRootView()
      }
    }
  }
}
