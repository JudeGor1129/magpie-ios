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
      .onChange(of: scenePhase) { _, phase in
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
          .presentationDetents([.medium, .large])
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
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
      }
    }
  }
}

struct NativeRootAlertsModifier: ViewModifier {
  @ObservedObject var model: NativeHostModel
  @Binding var showingNotice: Bool

  func body(content: Content) -> some View {
    content
      .confirmationDialog(externalTitle, isPresented: externalDialogBinding, titleVisibility: .visible) {
        Button("在其他 App 中打开") {
          model.confirmExternalURL()
        }
        Button("取消", role: .cancel) {
          model.cancelExternalURL()
        }
      } message: {
        Text("此链接会离开 Magpie。请确认你信任该目标位置；链接中的查询参数不会显示在此处。")
      }
      .alert("Magpie", isPresented: $showingNotice) {
        Button("知道了") { model.clearNotice() }
      } message: {
        Text(model.notice ?? "")
      }
  }

  private var externalTitle: String {
    guard let host = model.pendingExternalURL?.host, !host.isEmpty else {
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
