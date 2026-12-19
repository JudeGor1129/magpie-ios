import SwiftUI

struct NativeRootLifecycleModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .onAppear {
        model.startLocalIfNeeded()
      }
      .onOpenURL { url in
        model.handleIncomingURL(url)
      }
      .magpieOnChange(of: model.localState) { _, _ in
        model.advanceIncomingItems()
      }
      .magpieOnChange(of: model.isImportingLocalPlugin) { _, importing in
        if !importing { model.advanceIncomingItems() }
      }
      .magpieOnChange(of: model.pluginScreenIsVisible) { _, visible in
        if !visible { model.advanceIncomingItems() }
      }
      .magpieOnChange(of: scenePhase, initial: true) { _, phase in
        model.updateActivity(phase)
      }
  }
}

struct NativeRootPresentationStateModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Binding var showingImport: Bool
  @Binding var showingRemoteLink: Bool
  @Binding var showingNotice: Bool
  @Binding var shareItem: NativeShareItem?

  func body(content: Content) -> some View {
    content
      .magpieOnChange(of: model.pendingImport?.id, initial: true) { _, value in
        showingImport = value != nil
      }
      .magpieOnChange(of: model.pendingRemoteLink?.id, initial: true) { _, value in
        showingRemoteLink = value != nil
      }
      .magpieOnChange(of: model.notice != nil && !model.pluginScreenIsVisible && !model.incomingSheetActive, initial: true) { _, visible in
        showingNotice = visible
      }
      .magpieOnChange(of: model.selectedDocumentURL) { _, value in
        if let value, !model.pluginScreenIsVisible {
          shareItem = NativeShareItem(url: value)
        }
      }
  }
}

struct NativeIncomingPluginModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  let inPluginsScreen: Bool

  func body(content: Content) -> some View {
    content.sheet(item: Binding<NativeIncomingPlugin?>(get: {
      model.pluginScreenIsVisible == inPluginsScreen ? model.pendingIncomingPlugin : nil
    }, set: { value in
      if value == nil { model.deferIncomingPlugin() }
    }), onDismiss: {
      model.incomingSheetDidDismiss()
    }) { plugin in
      NavigationStack {
        List {
          Section("将导入本机 Magpie") {
            Label(plugin.fileName, systemImage: "puzzlepiece.extension")
            Text("安装后可能立即启用并执行插件代码，读取或修改本机请求。仅在信任文件来源和内容时继续。")
              .foregroundStyle(.secondary)
          }
          Section {
            Button("信任并导入") { model.confirmIncomingPlugin(plugin) }
              .disabled(model.localState != .running || model.isImportingLocalPlugin)
              .accessibilityIdentifier("magpie.plugins.confirmImport")
            if plugin.inboxFile != nil {
              Button("从收件箱移除", role: .destructive) { model.cancelIncomingPlugin() }
            }
          }
        }
        .magpiePage()
        .navigationTitle("导入插件？")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { model.deferIncomingPlugin() }
          }
        }
      }
      .magpieSheet()
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }
}

struct NativeRootSheetsModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Binding var selectedTab: Int
  @Binding var showingImport: Bool
  @Binding var showingRemoteLink: Bool
  @Binding var shareItem: NativeShareItem?
  @Binding var browserDestination: NativeBrowserDestination?

  func body(content: Content) -> some View {
    content
      .modifier(NativeIncomingPluginModifier(model: model, inPluginsScreen: false))
      .sheet(isPresented: $showingImport, onDismiss: {
        model.cancelImport()
        model.incomingSheetDidDismiss()
      }) {
        importSheet
      }
      .sheet(isPresented: $showingRemoteLink, onDismiss: {
        model.cancelRemoteSignInLink()
        model.incomingSheetDidDismiss()
      }) {
        remoteLinkSheet
      }
      .sheet(item: $shareItem) { item in
        NativeActivitySheet(items: [item.url])
          .magpieSheet()
          .presentationDetents([.medium, .large])
      }
      .sheet(item: $browserDestination) { item in
        NativeBrowserScreen(url: item.url)
          .ignoresSafeArea()
      }
  }

  private var importSheet: some View {
    Group {
      if let preview = model.pendingImport {
        NativeImportConfirmation(preview: preview) {
          model.confirmImport(preview)
          selectedTab = 0
        } onCancel: {
          model.cancelImport()
        }
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
      }
    }
  }

  private var remoteLinkSheet: some View {
    Group {
      if let preview = model.pendingRemoteLink {
        NativeRemoteSignInConfirmation(preview: preview) {
          model.confirmRemoteSignInLink(preview)
          selectedTab = 0
        } onCancel: {
          model.cancelRemoteSignInLink()
        }
        .magpieSheet()
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
      }
    }
  }
}

struct NativeRootAlertsModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Binding var showingNotice: Bool
  @Binding var browserDestination: NativeBrowserDestination?
  var inPluginsScreen = false

  func body(content: Content) -> some View {
    content
      .magpieOnChange(of: browserDestination?.id) { _, destination in
        if destination == nil { model.advanceIncomingItems() }
      }
      .magpieOnChange(of: model.pendingExternalURL) { _, url in
        if url == nil && browserDestination == nil { model.advanceIncomingItems() }
      }
      .magpieOnChange(of: model.notice) { _, notice in
        if notice == nil { model.advanceIncomingItems() }
      }
      .confirmationDialog(externalTitle, isPresented: externalDialogBinding, titleVisibility: .visible) {
        if let pendingURL = model.pendingExternalURL,
           let destination = NativeBrowserURLPolicy.externalDestination(from: pendingURL) {
          if NativeBrowserURLPolicy.webURL(from: destination) != nil {
            Button("在 Magpie 内置浏览器打开") {
              openInAppBrowser()
            }
            Button("用系统默认浏览器打开") {
              openInSystemBrowser()
            }
            if model.canUseSystemLogin {
              Button("沿用 Safari 登录") {
                model.beginSystemLogin()
              }
            }
          } else {
            Button("在其他 App 中打开") {
              openInSystemBrowser()
            }
          }
        }
        Button("取消", role: .cancel) {
          model.cancelExternalURL()
        }
      } message: {
        if let pendingURL = model.pendingExternalURL,
           NativeBrowserURLPolicy.externalDestination(from: pendingURL) == nil {
          Text("链接地址无效或包含不支持的格式，因此不会打开。")
        } else {
          Text("可在 Magpie 内置浏览器或系统默认浏览器打开。链接中的查询参数不会显示在此处。")
        }
      }
      .alert("Magpie", isPresented: $showingNotice) {
        Button("知道了") { model.clearNotice() }
      } message: {
        Text(model.notice ?? "")
      }
  }

  private func openInAppBrowser() {
    guard let pendingURL = model.pendingExternalURL,
          let destination = NativeBrowserURLPolicy.externalDestination(from: pendingURL),
          let webURL = NativeBrowserURLPolicy.webURL(from: destination) else {
      model.cancelExternalURL()
      model.setNotice("此链接不能在内置浏览器中打开。")
      return
    }
    model.cancelExternalURL()
    browserDestination = NativeBrowserDestination(url: webURL)
  }

  private func openInSystemBrowser() {
    guard let pendingURL = model.pendingExternalURL,
          let destination = NativeBrowserURLPolicy.externalDestination(from: pendingURL) else {
      model.cancelExternalURL()
      model.setNotice("此链接无效或不受支持。")
      return
    }
    model.confirmExternalURL()
  }

  private var externalTitle: String {
    guard let host = NativeBrowserURLPolicy.safeHostLabel(for: model.pendingExternalURL) else {
      return "打开外部链接？"
    }
    return "打开 \(host)？"
  }

  private var externalDialogBinding: Binding<Bool> {
    Binding(get: { model.pluginScreenIsVisible == inPluginsScreen && model.pendingExternalURL != nil }, set: { isPresented in
      if !isPresented { model.cancelExternalURL() }
    })
  }
}
