import CryptoKit
import SwiftUI
import UIKit

struct SnapshotView: View {
  @ObservedObject var center: SnapshotCenter
  @State private var restore: BackupRemoteSnapshot?
  @State private var disconnect: Bool = false
  @State private var rollback: Bool = false
  @State private var upload: Bool = false

  var body: some View {
    Form {
      Group {
        if center.pending {
          Section("等待重启") {
            Text("完全退出并重新打开 Magpie 后，备份会替换本机数据。此后在当前版本里做的改动不会合并。")
            Button("取消本次恢复", role: .destructive) { perform(.cancel) }
          }
        }
        if center.active {
          Section {
            LabeledContent("专用私有仓库", value: center.repository)
            if let date: Date = center.last { LabeledContent("上次上传", value: date.formatted()) }
            Button { upload = true } label: { Label("立即备份", systemImage: "icloud.and.arrow.up") }
              .confirmationDialog("上传加密备份？", isPresented: $upload, titleVisibility: .visible) {
                Button("加密并上传") { perform(.upload) }
              } message: { Text("首次备份会在你的 GitHub 账号下创建专用私有仓库。备份包含服务商配置及其中的密钥。") }
            Button { perform(.list) } label: { Label("查看历史备份", systemImage: "clock.arrow.circlepath") }
          } header: { Text("GitHub") } footer: { scope }
          .disabled(center.pending || center.locked)
          if !center.history.isEmpty { snapshots.disabled(center.pending || center.locked) }
          timing.disabled(center.pending || center.locked)
        } else if !center.pending && !center.locked {
          SnapshotSetup(center: center)
        }
        if let running: String = center.running {
          Section { ProgressView(running) }
        } else if !center.message.isEmpty {
          Section { Text(center.message).font(.callout).accessibilityIdentifier("magpie.backup.result") }
        }
        if center.hasPrevious && !center.pending {
          Section {
            Button("回到上一次恢复前", role: .destructive) { rollback = true }
              .confirmationDialog("回到恢复前的数据？", isPresented: $rollback, titleVisibility: .visible) {
                Button("准备回退", role: .destructive) { perform(.undo) }
              } message: { Text("下次完全重启 App 时替换当前数据。") }
          }
        }
        if center.active && !center.pending {
          Section {
            Button("断开 GitHub 备份", role: .destructive) { disconnect = true }
              .confirmationDialog("已在别处保管好恢复密钥？", isPresented: $disconnect, titleVisibility: .visible) {
                Button("移除本机令牌和恢复密钥", role: .destructive) { center.remove() }
              } message: { Text("这会停止自动备份。私有仓库不会被删除，丢失密钥后无法解密旧备份。") }
          }
        }
      }
      .listRowBackground(NativePalette.card)
      .disabled(center.busy)
    }
    .magpiePage()
    .navigationTitle("GitHub 备份")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { center.readState() }
  }

  private var scope: some View {
    Text("包括偏好、服务商和本机密钥、插件数据、用量与远程地址。不含设备钥匙串、网页 Cookie、缓存、日志和临时文件。每份最多 2 GiB。")
  }

  private var snapshots: some View {
    Section("选择要恢复的备份") {
      ForEach(center.history) { item in
        Button {
          restore = item
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text(item.date.formatted(date: .abbreviated, time: .standard))
            Text("\(item.id.prefix(8)) · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
      }
    }
    .alert("恢复这份备份？", isPresented: Binding(get: { restore != nil }, set: { if !$0 { restore = nil } }), presenting: restore) { selected in
      Button("校验并准备恢复", role: .destructive) { perform(.restore(selected)) }
      Button("取消", role: .cancel) {}
    } message: { selected in
      Text("\(selected.date.formatted()) 的备份会在下次完全重启时替换本机配置和数据，包括插件及其代码。只恢复你信任的备份。当前数据会保留一份供回退，远程密钥需重新填写。")
    }
  }

  private func option<Value>(_ path: WritableKeyPath<SnapshotSchedule, Value>) -> Binding<Value> {
    Binding(get: { center.schedule[keyPath: path] }, set: { value in
      var updated: SnapshotSchedule = center.schedule
      updated[keyPath: path] = value
      center.update(updated)
    })
  }

  private var timing: some View {
    Section {
      Picker("自动备份", selection: option(\.mode)) {
        Text("关闭").tag(SnapshotSchedule.Mode.off)
        Text("每天定时").tag(SnapshotSchedule.Mode.daily)
        Text("按间隔").tag(SnapshotSchedule.Mode.interval)
      }
      if center.schedule.mode == .interval {
        Stepper("每 \(center.schedule.interval) 小时", value: option(\.interval), in: 1...168)
      } else if center.schedule.mode == .daily {
        DatePicker("备份时间", selection: Binding(get: {
          Calendar.current.date(bySettingHour: center.schedule.hour, minute: center.schedule.minute, second: 0, of: Date()) ?? Date()
        }, set: { date in
          var value: SnapshotSchedule = center.schedule
          value.hour = Calendar.current.component(.hour, from: date)
          value.minute = Calendar.current.component(.minute, from: date)
          center.update(value)
        }), displayedComponents: .hourAndMinute)
      }
      if let due: Date = center.due { LabeledContent("下次计划", value: due.formatted()) }
      if !center.schedulerMessage.isEmpty { Text(center.schedulerMessage).font(.footnote).foregroundStyle(.secondary) }
    } footer: { Text("开启后自动上传同样范围的数据。iOS 决定后台执行时间，错过时在下次打开 App 后补做。") }
  }

  private func perform(_ action: SnapshotCenter.Action) {
    Task { await center.perform(action) }
  }
}

private struct SnapshotSetup: View {
  @ObservedObject var center: SnapshotCenter
  @State private var repository: String = "magpie-ios-backups"
  @State private var token: String = ""
  @State private var key: String = ""
  @State private var existing: Bool = false
  @State private var saved: Bool = false
  @State private var copied: Bool = false
  @Environment(\.scenePhase) private var phase

  var body: some View {
    Section {
      TextField("仓库名", text: $repository)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
      SecureField("个人访问令牌", text: $token)
        .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
      Link("在 GitHub 创建令牌", destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
    } header: { Text("GitHub 账号") } footer: {
      Text("使用你自己的令牌。新建私有仓库需要 Administration 写入权限，上传需要 Contents 读写权限。仅恢复时可以使用对该仓库的只读权限。只接受本功能创建的专用私有仓库。")
    }
    Section {
      Picker("恢复密钥", selection: $existing) {
        Text("首次备份").tag(false)
        Text("已有密钥").tag(true)
      }.pickerStyle(.segmented)
        .magpieOnChange(of: existing) { _, _ in key = ""; saved = false; copied = false }
      if existing {
        SecureField("输入原来的恢复密钥", text: $key)
          .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
      } else if key.isEmpty {
        Button("生成 256 位恢复密钥") {
          key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        }
      } else {
        if phase == .active {
          Text(key).font(.callout.monospaced()).privacySensitive().fixedSize(horizontal: false, vertical: true)
        }
        Button(copied ? "已复制，2 分钟后过期" : "复制恢复密钥") {
          UIPasteboard.general.setItems([["public.utf8-plain-text": key]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
          copied = true
        }
        Toggle("我已将密钥另存到安全位置", isOn: $saved)
      }
    } header: { Text("端到端加密") } footer: {
      Text("用 AES-256-GCM 在本机加密后上传。令牌与恢复密钥仅保存在这台设备的钥匙串，不会写入备份。换机恢复需要原密钥，GitHub 无法找回。")
    }
    Section {
      Button("保存备份设置") {
        guard let raw: Data = Data(base64Encoded: cleanKey), raw.count == 32 else { return }
        center.configure(SnapshotProfile(repository: repository.trimmingCharacters(in: .whitespacesAndNewlines), token: token.trimmingCharacters(in: .whitespacesAndNewlines), key: raw))
        if center.active { token = ""; key = "" }
      }
      .disabled(repository.isEmpty || token.isEmpty || (!existing && !saved) || Data(base64Encoded: cleanKey)?.count != 32)
    } footer: { Text("保存不会上传。备份包含本机配置、服务商密钥和插件数据。请勿共享仓库或恢复密钥。") }
  }

  private var cleanKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
}
