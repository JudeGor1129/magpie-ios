import SwiftUI

struct NativeConnectionsScreen: View {
  @ObservedObject var model: NativeHostModel
  var onOpen: (NativeConnection) -> Void
  @State private var showingEditor = false
  @State private var connectionToDelete: NativeConnection?
  @State private var filter: String = ""

  private var results: [NativeConnection] {
    NativeConnection.visible(model.remoteConnections, activeID: model.pageDataStoreIdentifier, filter: filter)
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          if model.remoteConnections.isEmpty {
            ContentUnavailableView("没有远程实例", systemImage: "network", description: Text("添加 Magpie Web 管理地址。Web 管理密钥与网关 API 密钥分开保存。"))
          } else if results.isEmpty {
            ContentUnavailableView.search(text: filter)
          } else {
            ForEach(results) { connection in
              connectionRow(connection)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                  Button(role: .destructive) {
                    connectionToDelete = connection
                  } label: {
                    Label("移除", systemImage: "trash")
                  }
                }
            }
          }
        } header: {
          Text("远程 Magpie")
        } footer: {
          Text("Web 管理密钥只会以 ?k= 方式发送到已保存的来源。网关 API 密钥单独保存，仅在你主动检查 /v1/models 时使用。远程页面不会获得原生 JavaScript 权限桥接。")
        }
        .listRowBackground(NativePalette.card)
        Section("本地实例") {
          Label(model.localState.title, systemImage: localStatusSymbol)
            .accessibilityIdentifier("magpie.status")
          Text("内置 Go 核心仅在 iOS 允许运行此 App 时提供服务。若需持续运行网关，请使用远程实例。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .listRowBackground(NativePalette.card)
      }
      .magpiePage()
      .navigationTitle("连接")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "名称或地址")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            showingEditor = true
          } label: {
            Label("添加远程实例", systemImage: "plus")
          }
          .disabled(model.isUITest)
        }
      }
      .sheet(isPresented: $showingEditor) {
        NativeConnectionEditor(model: model)
          .magpieSheet()
          .presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
      }
      .confirmationDialog("确定移除此远程实例？", isPresented: deleteDialogBinding, titleVisibility: .visible) {
        Button("移除", role: .destructive) {
          if let connectionToDelete {
            model.removeRemoteConnection(connectionToDelete)
          }
          connectionToDelete = nil
        }
        Button("取消", role: .cancel) {
          connectionToDelete = nil
        }
      } message: {
        Text("同时从钥匙串中删除已保存的凭据。")
      }
    }
    .accessibilityIdentifier("magpie.connections")
  }

  private func connectionRow(_ connection: NativeConnection) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(connection.name)
              .font(.headline)
            if connection.id == model.pageDataStoreIdentifier {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityLabel("当前实例")
            }
          }
          Text(Self.endpointLabel(connection.endpoint))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .textSelection(.enabled)
        }
        Spacer(minLength: 8)
        Text((model.remoteStatuses[connection.id] ?? .idle).title)
          .font(.caption)
          .foregroundStyle(statusColor(for: model.remoteStatuses[connection.id] ?? .idle))
          .multilineTextAlignment(.trailing)
      }
      HStack {
        Button {
          onOpen(connection)
        } label: {
          Label("打开 Web 管理页", systemImage: "safari")
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.isUITest)

        Button {
          model.checkRemoteConnection(connection)
        } label: {
          Label("检查 API", systemImage: "checkmark.icloud")
        }
        .buttonStyle(.bordered)
        .disabled(model.isUITest || model.remoteStatuses[connection.id] == .connecting)
      }
      .labelStyle(.titleAndIcon)
      .font(.subheadline)
    }
    .padding(.vertical, 5)
  }

  private var localStatusSymbol: String {
    switch model.localState {
    case .stopped:
      return "pause.circle"
    case .starting:
      return "arrow.trianglehead.2.clockwise"
    case .running:
      return "checkmark.circle.fill"
    case .stopping:
      return "stop.circle"
    case .failed:
      return "exclamationmark.triangle"
    }
  }

  private func statusColor(for status: NativeConnectionStatus) -> Color {
    switch status {
    case .connected:
      return .green
    case .failed:
      return .red
    case .connecting:
      return .orange
    case .idle, .needsGatewayCredential:
      return .secondary
    }
  }

  private var deleteDialogBinding: Binding<Bool> {
    Binding(get: { connectionToDelete != nil }, set: { value in
      if !value { connectionToDelete = nil }
    })
  }

  private static func endpointLabel(_ rawValue: String) -> String {
    NativeEndpointPolicy.displayEndpointLabel(rawValue)
  }
}

private struct NativeConnectionEditor: View {
  @ObservedObject var model: NativeHostModel
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var endpoint = "https://"
  @State private var webKey = ""
  @State private var gatewayKey = ""
  @State private var signInLink = ""
  @State private var errorMessage: String?
  @State private var showingError = false

  var body: some View {
    NavigationStack {
      Form {
        Section("实例") {
          TextField("连接名称", text: $name)
            .textInputAutocapitalization(.words)
            .accessibilityIdentifier("magpie.connection.name")
          TextField("https://magpie.example", text: $endpoint)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("magpie.connection.endpoint")
        }

        Section("导入 Web 管理登录链接") {
          SecureField("粘贴包含 ?k=… 的完整链接", text: $signInLink)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("magpie.connection.signin")
          Button("提取并验证链接") {
            extractSignInLink()
          }
          .disabled(signInLink.isEmpty)
          Text("保存时会从服务地址中移除密钥，并将其存入钥匙串。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }

        Section("凭据") {
          SecureField("Web 管理密钥（k）", text: $webKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("magpie.connection.webkey")
          SecureField("网关 API 密钥（可选）", text: $gatewayKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("magpie.connection.gatewaykey")
          Text("Web 管理认证与网关 API 认证相互独立。首次加载页面时会以 ?k= 发送 Web 管理密钥。只有点击“检查 API”时，才会以 Authorization: Bearer 发送网关 API 密钥。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      .magpiePage()
      .navigationTitle("添加远程实例")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { save() }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || endpoint.isEmpty || model.isUITest)
        }
      }
      .alert("连接未保存", isPresented: $showingError) {
        Button("知道了", role: .cancel) { }
      } message: {
        Text(errorMessage ?? "无法保存此连接。")
      }
    }
  }

  private func extractSignInLink() {
    do {
      let parsed = try NativeEndpointPolicy.parseRemoteSignInLink(signInLink)
      endpoint = parsed.endpoint.absoluteString
      webKey = parsed.webKey
      if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        name = parsed.endpoint.host ?? "远程 Magpie"
      }
      signInLink = ""
    } catch {
      errorMessage = "登录链接只能包含有效的 k 参数，并使用 HTTPS 或私有局域网 HTTP。"
      showingError = true
    }
  }

  private func save() {
    do {
      try model.saveRemoteConnection(name: name, endpoint: endpoint, webKey: webKey, gatewayKey: gatewayKey)
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
      showingError = true
    }
  }
}
