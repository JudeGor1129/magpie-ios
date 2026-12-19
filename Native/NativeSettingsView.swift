import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NativeSettingsScreen: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var updates: NativeUpdateCenter
  var onOpenSync: () -> Void
  var onShareFile: (URL) -> Void
  @State private var showingStop = false
  @State private var showingFileImporter = false
  @State private var selectedLANHost = ""
  @State private var localGatewayPort = "3425"
  @State private var showingGatewayKeyRotation = false
  @FocusState private var isGatewayPortFocused: Bool
  @FocusState private var isWebPortFocused: Bool


  var body: some View {
    MagpieNavigation {
      Form {
        Group {
          Section("本地 Magpie 核心") {
            MagpieLabeledRow("状态", value: model.localState.title)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("状态")
              .accessibilityValue(model.localState.title)
              .accessibilityIdentifier("magpie.status")
            Toggle("允许后台完成操作", isOn: $model.backgroundGraceEnabled)
              .accessibilityIdentifier("magpie.settings.backgroundGrace")
            Toggle("本机服务运行时保持亮屏", isOn: $model.keepScreenAwakeForLocalService)
              .accessibilityIdentifier("magpie.settings.keepAwake")
            Text("本机服务在空闲时保持监听。iOS 挂起应用后，新的连接无法唤醒服务。")
              .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("音频与定位选项") {
              NativeBackgroundOptions(service: model.backgroundSupport, enabled: model.backgroundGraceEnabled && model.localState == .running && !model.isUITest)
              Text("默认关闭。手动开启后，服务运行期间持续使用相应资源，会增加耗电。iOS 仍可能暂停应用。")
                .font(.footnote).foregroundStyle(.secondary)
            }
            if #available(iOS 26.0, *) {
              NativeGatewayContinuationRow(continuation: model.gatewayContinuation, enabled: model.backgroundGraceEnabled && model.localState == .running && !model.isUITest)
            } else {
              Text("后台时间由系统决定。导入文件或保存设置时，请尽量保持应用在前台。")
                .font(.footnote).foregroundStyle(.secondary)
            }
          }
          localProxy
          lanProxy
          NativeWebShareSection(model: model, share: model.webShare, onShareFile: onShareFile, portFocused: $isWebPortFocused)
          Section("服务管理") {
            if model.localState == .running || model.localState == .starting {
              Button("停止本地服务", role: .destructive) { showingStop = true }
                .disabled(model.isConfiguringLocalGateway)
            } else {
              Text("完全退出并重新打开 Magpie，可再次启动本地服务。")
                .font(.footnote).foregroundStyle(.secondary)
            }
          }
          Section("文件") {
            Button {
              showingFileImporter = true
            } label: {
              Label("选择文件", systemImage: "doc.badge.plus")
            }
            .disabled(model.isUITest)
            .listRowBackground(NativePalette.card)
            if let selected = model.selectedDocumentURL {
              HStack {
                Text(selected.lastPathComponent)
                  .lineLimit(1)
                Spacer()
                Button("分享") { onShareFile(selected) }
              }
            }
            Text("选取文件后可以分享给其他 App，不会自动导入或修改本机配置。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }

          Section("数据与应用") {
            Button(action: onOpenSync) {
              Label("同步与备份", systemImage: "arrow.triangle.2.circlepath.icloud")
            }
            .accessibilityIdentifier("magpie.settings.sync")
            .accessibilityHint("打开本机 Magpie 的同步与备份设置")
            NavigationLink {
              NativeUpdatesView(center: updates)
            } label: {
              Label("版本更新", systemImage: "arrow.triangle.2.circlepath")
            }
            .accessibilityIdentifier("magpie.settings.updates")
            NavigationLink {
              NativeAboutScreen(version: updates.currentVersion)
            } label: {
              MagpieLabeledRow {
                Text(verbatim: updates.currentVersion)
              } label: {
                Label("关于 Magpie", systemImage: "info.circle")
              }
            }
            .accessibilityIdentifier("magpie.settings.about")
          }
          if model.isUITest {
            Section("UI 测试隔离") {
              Label("当前处于 UI 测试模式，使用独立临时数据目录并关闭远程网络。", systemImage: "checkmark.shield")
            }
          }
        }
        .listRowBackground(NativePalette.card)
      }
      .magpiePage()
      .navigationTitle("设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("完成") {
            isGatewayPortFocused = false
            isWebPortFocused = false
          }
        }
      }
      .onAppear {
        selectedLANHost = !info.addresses.contains(info.host)
          ? model.localGatewayInfo.addresses.first ?? ""
          : model.localGatewayInfo.host
        localGatewayPort = String(model.localGatewayInfo.port)
        model.refreshLocalGatewayInfo()
        if model.localState == .running && !model.isUITest { model.webShare.refresh() }
      }
      .magpieOnChange(of: model.localState) { _, state in
        if state == .running && !model.isUITest { model.webShare.refresh() }
      }
      .magpieOnChange(of: model.localGatewayInfo.host) { _, host in
        if info.addresses.contains(host) { selectedLANHost = host }
      }
      .magpieOnChange(of: model.localGatewayInfo.port) { _, port in
        localGatewayPort = String(port)
      }
      .magpieOnChange(of: model.localGatewayInfo.addresses) { _, addresses in
        if !addresses.contains(selectedLANHost) {
          selectedLANHost = addresses.first ?? ""
        }
      }
      .magpieOnChange(of: model.appActivity) { _, activity in
        if activity == .background { model.hideLocalGatewayAPIKey() }
      }
      .onDisappear {
        model.webShare.hideKey()
        model.hideLocalGatewayAPIKey()
      }
      .sheet(isPresented: $showingFileImporter) {
        NativeDocumentPicker(contentTypes: [.item], allowsMultipleSelection: true) { result in
          showingFileImporter = false
          Task { @MainActor in
            model.selectDocument(result)
          }
        }
      }
      .confirmationDialog("停止本机服务？", isPresented: $showingStop, titleVisibility: .visible) {
        Button("停止", role: .destructive) { model.stopLocal() }
        Button("取消", role: .cancel) { }
      } message: {
        Text("正在处理的请求可能中断。需要完全退出并重新打开 App 才能恢复。")
      }
      .confirmationDialog("生成新的网关 API 密钥？", isPresented: $showingGatewayKeyRotation, titleVisibility: .visible) {
        Button("重新生成", role: .destructive) {
          model.configureLocalGateway(host: selectedLANHost, port: String(info.port), enabled: info.enabled, rotateKey: true)
        }
        Button("取消", role: .cancel) { }
      } message: {
        Text("旧网关 API 密钥会立刻失效；需要更新所有使用它的客户端。")
      }
    }
  }

  private var info: NativeLocalGatewayInfo { model.localGatewayInfo }
  private var busy: Bool { model.localState != .running || model.isConfiguringLocalGateway || model.isUITest }

  private var localProxy: some View {
    Section {
      if !info.localURL.isEmpty {
        addressButton(info.localURL, id: "magpie.settings.localGateway.address")
      }
      HStack {
        Text("监听端口")
        TextField("3425", text: $localGatewayPort)
          .multilineTextAlignment(.trailing)
          .keyboardType(.numberPad)
          .focused($isGatewayPortFocused)
          .disabled(busy)
          .accessibilityIdentifier("magpie.settings.localGateway.port")
      }
      if localGatewayPort != String(info.port) || (info.enabled && selectedLANHost != info.host) {
        Button("应用地址和端口") {
          isGatewayPortFocused = false
          model.configureLocalGateway(host: selectedLANHost, port: localGatewayPort, enabled: info.enabled)
        }
        .disabled(busy)
        .accessibilityIdentifier("magpie.settings.localGateway.apply")
      }
      if let key = model.revealedLocalGatewayAPIKey {
        Text(key).font(.footnote.monospaced()).privacySensitive()
          .accessibilityIdentifier("magpie.settings.localGateway.apiKey")
        Button("复制 API 密钥") {
          UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: key]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
          model.hideLocalGatewayAPIKey()
          model.setNotice("已复制到本机剪贴板，2 分钟后过期。")
        }
        Button("隐藏 API 密钥") { model.hideLocalGatewayAPIKey() }
      } else {
        Button { model.refreshLocalGatewayInfo(revealAPIKey: true) } label: {
          Label("显示 API 密钥", systemImage: "key")
        }
        .disabled(busy || !info.keyReady)
        .accessibilityIdentifier("magpie.settings.localGateway.reveal")
      }
      Button("重新生成 API 密钥") { showingGatewayKeyRotation = true }
        .disabled(busy)
        .accessibilityIdentifier("magpie.settings.localGateway.rotateKey")
      if model.isConfiguringLocalGateway { ProgressView("正在应用设置") }
      if !info.error.isEmpty { Text(info.error).font(.footnote).foregroundStyle(.orange) }
    } header: {
      Text("本机代理")
    } footer: {
      Text("在同一台设备的客户端填写上方地址和 Magpie API 密钥。服务商密钥保留在 Magpie 中。")
    }
  }

  private func addressButton(_ address: String, id: String) -> some View {
    Button {
      UIPasteboard.general.string = address
      model.setNotice("已复制网关地址。")
    } label: {
      HStack {
        Text(address).font(.footnote.monospaced()).multilineTextAlignment(.leading)
        Spacer(minLength: 8)
        Image(systemName: "doc.on.doc")
      }
    }
    .accessibilityHint("复制地址")
    .accessibilityIdentifier(id)
  }

  private var lanProxy: some View {
    Section {
      Toggle("允许局域网访问", isOn: Binding(
        get: { info.enabled },
        set: { enabled in
          isGatewayPortFocused = false
          model.configureLocalGateway(host: selectedLANHost, port: enabled ? localGatewayPort : String(info.port), enabled: enabled)
        }
      ))
      .disabled(busy || (!info.enabled && (!info.keyReady || selectedLANHost.isEmpty)))
      .accessibilityIdentifier("magpie.settings.localGateway.enabled")
      if !info.addresses.isEmpty {
        Picker("共享地址", selection: $selectedLANHost) {
          ForEach(info.addresses, id: \.self) { address in Text(address).tag(address) }
        }
        .disabled(busy)
        .accessibilityIdentifier("magpie.settings.localGateway.host")
      } else {
        Text("请连接 Wi-Fi 后刷新地址。")
          .font(.footnote).foregroundStyle(.secondary)
      }
      if info.enabled && !info.lanURL.isEmpty {
        addressButton(info.lanURL, id: "magpie.settings.localGateway.lanAddress")
        DisclosureGroup("HTTPS 证书") {
          Text("请先核对 SHA-256 指纹，并仅在需要的客户端中信任此 CA。")
            .font(.footnote).foregroundStyle(.secondary)
          Text(info.caFingerprint).font(.caption.monospaced()).textSelection(.enabled)
          Button {
            if let certificate = model.localGatewayCACertificateFile() { onShareFile(certificate) }
          } label: { Label("导出 CA 证书", systemImage: "square.and.arrow.up") }
        }
      }
      Button("刷新地址") { model.refreshLocalGatewayInfo() }.disabled(busy)
    } header: {
      Text("局域网 API 共享")
    } footer: {
      Text("通过 HTTPS 在所选地址共享网关。其他设备需使用有效的 Magpie 密钥。每次重新启动 App 后共享自动关闭。")
    }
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

private struct NativeAboutScreen: View {
  let version: String
  private let build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

  var body: some View {
    Form {
      Group {
        Section {
          VStack(spacing: 8) {
            Image(systemName: NativePalette.aboutSymbol)
              .font(.system(size: 42, weight: .medium))
              .foregroundStyle(.indigo)
              .accessibilityHidden(true)
            Text("Magpie iOS").font(.title2.bold())
            Text(verbatim: "\(version) (\(build))").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
          }
          .padding(.vertical, 12)
          .frame(maxWidth: .infinity)
        }
        Section("项目") {
          Link(destination: URL(string: "https://github.com/Zerolost/magpie-ios")!) {
            Label("Zerolost/magpie-ios", systemImage: "chevron.left.forwardslash.chevron.right")
          }
          .accessibilityIdentifier("magpie.about.project")
        }
        Section {
          Link(destination: URL(string: "https://github.com/yetone/magpie")!) {
            Label("yetone/magpie", systemImage: "heart")
          }
          .accessibilityIdentifier("magpie.about.upstream")
        } header: {
          Text("上游致谢")
        } footer: {
          Text("感谢 yetone 和 Magpie 社区的贡献。本项目沿用了 Magpie 的核心服务、管理网页和插件系统，并为 iPhone 和 iPad 适配了原生界面。")
        }
        Section("插件运行") {
          Text("本机支持安装 npm 和公开 GitHub 仓库里的插件。需要完整 Bun、原生 Node 模块或桌面进程的插件，请在远程实例中运行。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        Section("隐私与兼容性") {
          if #available(iOS 17.0, *) {
            Label("每个远程实例单独持久保存 Cookie，远程页面无法使用原生权限桥接。", systemImage: "hand.raised")
          } else {
            Label("每个远程实例单独在内存中保存 Cookie，重启 App 后清空。远程页面无法使用原生权限桥接。", systemImage: "hand.raised")
          }
          Label("服务地址保存在 App 沙盒中，远程密钥保存在钥匙串。", systemImage: "lock.shield")
          Label("支持 iOS 15 及以上版本。", systemImage: "iphone")
        }
      }
      .listRowBackground(NativePalette.card)
    }
    .magpiePage()
    .navigationTitle("关于 Magpie")
    .navigationBarTitleDisplayMode(.inline)
  }
}
