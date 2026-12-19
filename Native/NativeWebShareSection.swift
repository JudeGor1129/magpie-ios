import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NativeWebShareSection: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var share: NativeWebShareModel
  let onShareFile: (URL) -> Void
  let portFocused: FocusState<Bool>.Binding
  @State private var selectedHost: String = ""
  @State private var port: String = "3426"
  @State private var rotateConfirmation: Bool = false
  @State private var confirmStart: Bool = false

  private var info: NativeWebShareInfo { share.info }
  private var busy: Bool { model.localState != .running || model.isUITest || share.isConfiguring }
  private var validPort: Bool { (1024...65535).contains(Int(port) ?? 0) }
  private var canStart: Bool { info.addresses.contains(selectedHost) && validPort }

  var body: some View {
    Section {
      Toggle("共享管理网页", isOn: Binding(
        get: { info.enabled },
        set: { enabled in
          portFocused.wrappedValue = false
          if enabled {
            confirmStart = true
          } else {
            share.configure(host: info.host, port: String(info.port), enabled: false)
          }
        }
      ))
      .accessibilityIdentifier("magpie.webShare.enabled")
      .disabled(busy || (!info.enabled && !canStart))
      .confirmationDialog("允许其他设备管理本机 Magpie？", isPresented: $confirmStart, titleVisibility: .visible) {
        Button("开启网页共享") { share.configure(host: selectedHost, port: port, enabled: true) }
        Button("取消", role: .cancel) {}
      } message: {
        Text("持有网页密钥的设备可以查看和修改配置。请只在可信网络中开启。")
      }
      if share.isConfiguring { ProgressView("正在更新共享状态") }
      if info.enabled {
        connection
      } else {
        addressPicker
      }
      if !info.error.isEmpty && (info.enabled || !info.addresses.isEmpty || !info.error.hasPrefix("没有可用")) {
        Text(info.error).font(.footnote).foregroundStyle(.orange)
      }
      Button {
        portFocused.wrappedValue = false
        share.refresh()
      } label: {
        Label("刷新网页地址", systemImage: "arrow.clockwise")
      }
      .disabled(busy)
      .accessibilityIdentifier("magpie.webShare.refresh")
    } header: {
      Text("局域网管理网页")
    } footer: {
      Text(info.enabled ? "其他设备连入同一 Wi-Fi 或此 iPhone 的个人热点后，在浏览器打开上方地址，输入网页密钥。请让 Magpie 保持在前台。" : "多台设备可在浏览器中使用完整管理页。网页密钥与 API 密钥分开，重启 App 后共享自动关闭。")
    }
    .magpieOnChange(of: info, initial: true) { previous, current in
      if !current.addresses.contains(selectedHost) || current.enabled {
        selectedHost = current.addresses.contains(current.host) ? current.host : current.addresses.first ?? ""
      }
      if previous.port != current.port || current.enabled || previous == current { port = String(current.port) }
    }
    .onDisappear { share.hideKey() }
  }

  @ViewBuilder
  private var addressPicker: some View {
    if info.addresses.isEmpty {
      Text("请先连接 Wi-Fi，或让另一台设备加入个人热点，再刷新网页地址。")
        .font(.footnote).foregroundStyle(.secondary)
    } else {
      Picker("监听地址", selection: $selectedHost) {
        if !info.addresses.contains(selectedHost) { Text("请选择").tag("") }
        ForEach(info.addresses, id: \.self) { address in Text(address).tag(address) }
      }
      .disabled(busy)
      .accessibilityIdentifier("magpie.webShare.host")
    }
    HStack {
      Text("网页端口")
      TextField("3426", text: $port)
        .keyboardType(.numberPad)
        .focused(portFocused)
        .multilineTextAlignment(.trailing)
        .disabled(busy)
        .accessibilityIdentifier("magpie.webShare.port")
    }
    if !validPort {
      Text("请输入 1024 至 65535 之间的端口。")
        .foregroundStyle(.orange).font(.footnote)
    }
  }

  @ViewBuilder
  private var connection: some View {
    Button {
      UIPasteboard.general.string = info.lanURL
      model.setNotice("已复制网页地址。")
    } label: {
      HStack {
        Text(info.lanURL).font(.footnote.monospaced()).multilineTextAlignment(.leading)
        Spacer(minLength: 8)
        Image(systemName: "doc.on.doc")
      }
    }
    .disabled(busy || info.lanURL.isEmpty)
    .accessibilityIdentifier("magpie.webShare.address")
    .accessibilityHint("复制网页地址")
    DisclosureGroup("浏览器证书") {
      Text("通过可信渠道发送 CA 证书，在另一台设备核对下方 SHA-256 指纹后再信任。仅向需要使用 Magpie 的设备授权。")
        .font(.footnote).foregroundStyle(.secondary)
      Text(info.caFingerprint).font(.caption.monospaced()).textSelection(.enabled)
      Button {
        if let file: URL = share.webShareCACertificateFile() { onShareFile(file) }
      } label: {
        Label("导出 CA 证书", systemImage: "square.and.arrow.up")
      }
      .disabled(busy || info.caCertificate.isEmpty)
    }
    if let key = share.revealedWebKey {
      Text(key).font(.footnote.monospaced()).privacySensitive()
        .accessibilityIdentifier("magpie.webShare.key")
      Button("复制网页密钥") {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: key]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        share.hideKey()
        model.setNotice("已复制到本机剪贴板，2 分钟后过期。")
      }
      Button("隐藏网页密钥") { share.hideKey() }
    } else {
      Button { share.refresh(revealKey: true) } label: {
        Label("显示网页密钥", systemImage: "key")
      }
      .disabled(busy)
      .accessibilityIdentifier("magpie.webShare.reveal")
    }
    Button("更换网页密钥") { rotateConfirmation = true }
      .disabled(busy)
      .confirmationDialog("更换网页密钥？", isPresented: $rotateConfirmation, titleVisibility: .visible) {
        Button("更换并断开现有连接", role: .destructive) {
          share.configure(host: info.host, port: String(info.port), enabled: true, rotate: true)
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("已登录的设备需要使用新密钥重新登录。")
      }
  }
}
