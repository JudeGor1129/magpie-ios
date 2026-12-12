import SwiftUI
import UniformTypeIdentifiers

struct NativeSettingsScreen: View {
  @ObservedObject var model: NativeHostModel
  var onShareFile: (URL) -> Void
  @State private var showingFileImporter = false
  @State private var showingRestartInfo = false

  var body: some View {
    NavigationStack {
      Form {
        Section("本地 Magpie 核心") {
          LabeledContent("状态", value: model.localState.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("状态")
            .accessibilityValue(model.localState.title)
            .accessibilityIdentifier("magpie.status")
          if let notice = model.foregroundNotice {
            Label(notice, systemImage: "moon.zzz")
              .font(.footnote)
              .foregroundStyle(.orange)
          }
          if model.localState == .running || model.localState == .starting {
            Button(role: .destructive) {
              model.stopLocal()
            } label: {
              Label("停止本地服务", systemImage: "stop.fill")
            }
          } else if model.localState == .stopped {
            Button {
              showingRestartInfo = true
            } label: {
              Label("重新启动本地服务", systemImage: "arrow.clockwise")
            }
            .disabled(true)
          } else {
            Text("服务启动失败或停止后，请退出并重新打开 App 再试。本地 Go 核心每个进程只启动一次。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          Text("离开 Magpie 后，iOS 可能会暂停本地进程。本 App 不保证网关在后台仍持续可用。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        Section("文件") {
          Button {
            showingFileImporter = true
          } label: {
            Label("选择文件", systemImage: "doc.badge.plus")
          }
          .disabled(model.isUITest)
          if let selected = model.selectedDocumentURL {
            HStack {
              Text(selected.lastPathComponent)
                .lineLimit(1)
              Spacer()
              Button("分享") { onShareFile(selected) }
            }
          }
          Text("通过 iOS“文件”选择器选取文件。选取操作不会导入或修改 Magpie 配置；使用“分享”可将文件发送到其他 App。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        Section("插件运行") {
          Text("Magpie 主界面左上角实例菜单中的“插件管理与运行”打开插件面板。本机可运行编译内置的 Go 插件，以及由 moejs 执行、导出受支持钩子或策略的网关中间件。")
            .font(.footnote)
          Text("moejs 不提供 Node/Bun API，且本机导入仅支持受限的单文件中间件。OpenCode/pi、异步钩子、插件工具和页面服务需由远程实例运行；npm/Git 安装器也需要远程主机提供 Bun。请先在“连接”中保存远程实例，再到插件面板选择“远程实例”。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        Section("隐私与兼容性") {
          Label("远程页面使用 WKWebView 持久 Cookie 存储，不会获得原生 JavaScript 权限桥接。", systemImage: "hand.raised")
          Label("服务地址保存在 App 沙盒中，远程密钥保存在钥匙串。", systemImage: "lock.shield")
          Label("支持 iOS 17 及以上版本；在 iOS 26 上使用系统原生 Liquid Glass 效果。", systemImage: "sparkles")
        }

        if model.isUITest {
          Section("UI 测试隔离") {
            Label("当前处于 UI 测试模式，使用独立临时数据目录并关闭远程网络。", systemImage: "checkmark.shield")
          }
        }
      }
      .navigationTitle("设置")
      .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
        model.selectDocument(result)
      }
      .alert("需要重启", isPresented: $showingRestartInfo) {
        Button("知道了", role: .cancel) { }
      } message: {
        Text("停止后不会在同一进程内重新启动本地 Go 核心。请退出并重新打开 Magpie。")
      }
    }
    .accessibilityIdentifier("magpie.settings")
  }
}

struct NativeActivitySheet: UIViewControllerRepresentable {
  var items: [Any]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
  }
}
