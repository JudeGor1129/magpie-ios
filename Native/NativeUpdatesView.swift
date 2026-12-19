import SwiftUI
import UIKit

struct NativeUpdatesView: View {
  @ObservedObject var center: NativeUpdateCenter
  @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

  var body: some View {
    Form {
      Section {
        MagpieLabeledRow("当前版本", value: center.currentVersion.isEmpty ? "未知" : center.currentVersion)
        Toggle("自动检查更新", isOn: Binding(get: { center.automatic }, set: { center.setAutomatic($0) }))
          .disabled(center.isUITest)
          .accessibilityIdentifier("magpie.updates.automatic")
      } footer: {
        Text("开启后，启动或回到前台时会向 GitHub 检查更新，仅自动提示正式版。检查成功后 6 小时内不会重复自动检查。")
      }
      Section {
        if center.status == .checking {
          HStack {
            ProgressView().accessibilityHidden(true)
            Text("正在检查更新…")
            Spacer()
            Button("取消") { center.cancel() }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("magpie.updates.cancel")
          }
        } else {
          Button {
            center.checkManually()
          } label: {
            Label("检查更新", systemImage: "arrow.clockwise")
          }
          .disabled(center.isUITest)
          .accessibilityIdentifier("magpie.updates.check")
        }
        if center.isUITest {
          Text("UI 测试模式已关闭远程网络。")
        } else {
          feedback
        }
      } footer: {
        Text("手动检查包含预发布版。更新说明来自 Zerolost/magpie-ios 的 GitHub Releases。")
      }
      if !center.releases.isEmpty {
        Section("可用版本") {
          ForEach(center.releases) { release in
            NavigationLink {
              NativeUpdateDetail(release: release, onIgnore: nil)
            } label: {
              NativeUpdateNotes(release: release, preview: true)
            }
            .accessibilityHint("查看完整更新说明和下载选项")
          }
        }
      }
    }
    .magpiePage()
    .animation(reduceMotion ? nil : .magpieNavigation, value: center.status)
    .navigationTitle("版本更新")
    .navigationBarTitleDisplayMode(.inline)
  }

  @ViewBuilder
  private var feedback: some View {
    switch center.status {
    case .failed(let message):
      Label(message, systemImage: "exclamationmark.triangle")
        .foregroundStyle(.secondary)
    case .cancelled:
      Text("已取消检查。")
        .foregroundStyle(.secondary)
    case .checked where center.releases.isEmpty:
      Label("没有比本机更新的版本。", systemImage: "checkmark.circle")
    default:
      EmptyView()
    }
  }
}

private struct NativeUpdateNotes: View {
  let release: NativeUpdateRelease
  let preview: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: release.tag)
        .font(preview ? .headline : .title2.bold())
        .accessibilityAddTraits(.isHeader)
      if release.isPrerelease {
        Label("预发布版", systemImage: "testtube.2")
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.secondary)
      }
      if release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text("此版本未提供更新说明。")
          .foregroundStyle(.secondary)
      } else if preview {
        Text(verbatim: release.notes)
          .font(.subheadline)
          .lineLimit(3)
          .foregroundStyle(.secondary)
      } else {
        Text(verbatim: release.notes)
          .lineLimit(nil)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 4)
  }
}

struct NativeUpdateDetail: View {
  let release: NativeUpdateRelease
  let onIgnore: ((NativeUpdateCenter.PromptChoice) -> Void)?
  @State private var opening: Bool = false
  @State private var showFailure: Bool = false

  var body: some View {
    List {
      Section("更新说明") {
        NativeUpdateNotes(release: release, preview: false)
      }
      Section {
        if let package: NativeUpdatePackage = release.package {
          Button {
            open(package)
          } label: {
            Label("在 LCSign 中下载并导入", systemImage: "arrow.down.app")
          }
          .disabled(opening)
          .accessibilityIdentifier("magpie.updates.lcsign")
          Text(verbatim: package.name)
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else {
          Label("此版本没有可安全导入的 IPA 或 TIPA 文件。", systemImage: "info.circle")
            .foregroundStyle(.secondary)
        }
      } footer: {
        if let package: NativeUpdatePackage = release.package {
          Text(package.sha256 == nil
            ? "GitHub 未提供 SHA-256 校验值。导入后仍需自行签名和安装。"
            : "LCSign 会使用 GitHub 提供的 SHA-256 校验下载。导入后仍需自行签名和安装。")
        }
      }
      if let onIgnore {
        Section {
          Button("忽略本次更新") { onIgnore(.skipVersion) }
            .accessibilityIdentifier("magpie.updates.ignoreOnce")
          Button("忽略以后更新") { onIgnore(.disableAutomatic) }
            .accessibilityIdentifier("magpie.updates.ignoreFuture")
        } footer: {
          Text("忽略本次更新后，不再自动提醒此版本。忽略以后更新将关闭自动检查。仍可在设置中手动检查或重新开启。")
        }
      }
    }
    .magpiePage()
    .navigationTitle(onIgnore == nil ? "版本详情" : "发现新版本")
    .navigationBarTitleDisplayMode(.inline)
    .alert("无法打开 LCSign", isPresented: $showFailure) {
      Button("复制下载链接") {
        UIPasteboard.general.url = release.package?.download
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("请确认已安装支持导入链接的 LCSign。也可以复制此版本的 GitHub 下载链接。")
    }
  }

  private func open(_ package: NativeUpdatePackage) {
    guard !opening else { return }
    opening = true
    UIApplication.shared.open(package.importURL, options: [:]) { opened in
      opening = false
      showFailure = !opened
    }
  }
}
