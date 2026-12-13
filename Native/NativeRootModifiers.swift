import SwiftUI

struct NativeRootLifecycleModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .onAppear {
        model.startLocalIfNeeded()
        model.openWebView("providers")
      }
      .onOpenURL { url in
        model.handleIncomingURL(url)
      }
      .onChange(of: scenePhase, initial: true) { _, phase in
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
      .onChange(of: model.pendingImport?.id) { _, value in
        showingImport = value != nil
      }
      .onChange(of: model.pendingRemoteLink?.id) { _, value in
        showingRemoteLink = value != nil
      }
      .onChange(of: model.notice) { _, value in
        showingNotice = value != nil
      }
      .onChange(of: model.selectedDocumentURL) { _, value in
        if let value {
          shareItem = NativeShareItem(url: value)
        }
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
      .sheet(isPresented: $showingImport, onDismiss: model.cancelImport) {
        importSheet
      }
      .sheet(isPresented: $showingRemoteLink, onDismiss: model.cancelRemoteSignInLink) {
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

  func body(content: Content) -> some View {
    content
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
    Binding(get: { model.pendingExternalURL != nil }, set: { isPresented in
      if !isPresented { model.cancelExternalURL() }
    })
  }
}
