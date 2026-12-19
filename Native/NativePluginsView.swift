import SwiftUI
import UniformTypeIdentifiers

struct NativePluginSource: Sendable {
  var fileName: String
  var source: String
}

enum NativePluginFileError: Error, Equatable, LocalizedError {
  case invalidFilename
  case unsupportedExtension
  case empty
  case tooLarge
  case invalidUTF8
  case containsNUL

  var errorDescription: String? {
    switch self {
    case .invalidFilename:
      return "文件名无效，或文件名过长。"
    case .unsupportedExtension:
      return "请选择单文件中间件、.hooks、.tools 或 .plugin 脚本。"
    case .empty:
      return "插件源码文件为空。"
    case .tooLarge:
      return "插件源码不能超过 1 MiB。"
    case .invalidUTF8:
      return "插件源码必须是有效的 UTF-8 文本。"
    case .containsNUL:
      return "插件源码不能包含 NUL 字符。"
    }
  }
}

enum NativePluginFilePolicy {
  static let maximumByteCount = 1_048_576
  private static let suffixes: [String] = [".middleware.js", ".middleware.mjs", ".gateway.js", ".gateway.mjs"] + ["hooks", "tools", "plugin"].flatMap { kind in
    ["js", "mjs", "ts", "mts"].map { ext in ".\(kind).\(ext)" }
  }

  static func validateFilename(_ fileName: String) throws {
    guard !fileName.isEmpty, fileName.utf8.count <= 128,
          !fileName.contains("/"), !fileName.contains("\\"), !fileName.contains(":"),
          fileName.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else {
      throw NativePluginFileError.invalidFilename
    }
    let lowercased = fileName.lowercased()
    guard let suffix = suffixes.first(where: { lowercased.hasSuffix($0) }) else {
      throw NativePluginFileError.unsupportedExtension
    }
    let stem = String(fileName.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stem.isEmpty else { throw NativePluginFileError.invalidFilename }
  }

  static func decode(fileName: String, data: Data) throws -> NativePluginSource {
    try validateFilename(fileName)
    guard data.count <= maximumByteCount else { throw NativePluginFileError.tooLarge }
    guard !data.isEmpty else { throw NativePluginFileError.empty }
    guard !data.contains(0) else { throw NativePluginFileError.containsNUL }
    guard let source = String(data: data, encoding: .utf8) else { throw NativePluginFileError.invalidUTF8 }
    return NativePluginSource(fileName: fileName, source: source)
  }
}

enum NativePluginBundleError: Error, Equatable, LocalizedError {
  case unsupportedType
  case empty
  case tooLarge

  var errorDescription: String? {
    switch self {
    case .unsupportedType:
      return "请选择 ZIP、.bundle 或预打包的 bundle.js 文件。"
    case .empty:
      return "插件包为空。"
    case .tooLarge:
      return "插件包不能超过 20 MiB。"
    }
  }
}

enum NativePluginBundlePolicy {
  static let maximumArchiveByteCount = 20 * 1_048_576

  static func isStandalone(_ name: String) -> Bool {
    let value: String = name.lowercased()
    return value.hasSuffix(".bundle") || ["bundle.js", "bundle.mjs", "bundle.cjs"].contains { value == $0 || value.hasSuffix("." + $0) }
  }

  static func validate(fileName: String, data: Data) throws {
    guard URL(fileURLWithPath: fileName).pathExtension.lowercased() == "zip" || isStandalone(fileName) else {
      throw NativePluginBundleError.unsupportedType
    }
    guard !data.isEmpty else { throw NativePluginBundleError.empty }
    guard data.count <= maximumArchiveByteCount else { throw NativePluginBundleError.tooLarge }
  }
}

struct NativePluginsScreen: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var session: NativePageSession
  @State private var selectedMode: PluginMode = .local
  @State private var showingRemotePage = false
  @State private var showingLocalPluginImporter = false
  @State private var pickedPlugin: Result<[URL], Error>?
  @State private var openLocalWhenReady = false
  @State private var showingHelp = false
  @State private var browserDestination: NativeBrowserDestination?
  @State private var shareItem: NativeShareItem?
  @State private var showingNotice = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var tools: NativePluginTools {
    let mode = Binding<PluginMode>(get: { selectedMode }, set: { choice in
      guard selectedMode != choice else { return }
      selectedMode = choice
      if choice == .local {
        activateLocalPlugins()
      } else {
        openLocalWhenReady = false
      }
    })
    return NativePluginTools(model: model, mode: mode, showHelp: { showingHelp = true }, openImporter: {
      model.pluginFilePickerIsVisible = true
      showingLocalPluginImporter = true
    }, chooseRemote: { showingRemotePage = false })
  }

  private var showsWeb: Bool {
    selectedMode == .local ? !session.pageIsRemote : showingRemotePage && session.pageIsRemote
  }

  var body: some View {
    ZStack {
      if showsWeb {
        NativeWebScreen(model: model, session: session, pageControls: session.controls, requestedView: "plugins", pluginTools: tools)
      } else {
        NavigationStack {
          Group {
            if selectedMode == .local {
              localPageUnavailable
            } else {
              remoteMode
            }
          }
          .navigationTitle("插件")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { tools }
        }
      }
    }
    .animation(reduceMotion ? nil : .magpieNavigation, value: selectedMode)
    .onAppear {
      if session.pageIsRemote {
        selectedMode = .remote
        showingRemotePage = true
      } else if selectedMode == .local && session.pageURL == nil && model.pluginScreenIsVisible {
        activateLocalPlugins()
      }
    }
    .magpieOnChange(of: model.pluginImportRevision) { _, _ in
      selectedMode = .local
      showingRemotePage = false
    }
    .magpieOnChange(of: session.pageIsRemote) { _, isRemote in
      selectedMode = isRemote ? .remote : .local
      showingRemotePage = isRemote
    }
    .magpieOnChange(of: model.localState) { _, state in
      guard openLocalWhenReady || (model.pluginScreenIsVisible && selectedMode == .local && session.pageURL == nil) else { return }
      switch state {
      case .running:
        openLocalWhenReady = false
        session.openLocalView("plugins")
      case .failed:
        openLocalWhenReady = false
      case .stopped, .starting, .stopping:
        break
      }
    }
    .sheet(isPresented: $showingHelp) {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            Label(model.localState.title, systemImage: localStatusSymbol)
              .font(.headline)
              .accessibilityIdentifier("magpie.plugins.localStatus")
            Text("安装与导入").font(.headline)
            Text("插件页可安装 npm 包和公开 GitHub 插件；本机会校验依赖并打包。也支持导入 JS/TS 工具、Bun 请求钩子、.bundle、*.bundle.js 和 ZIP。仅导入可信来源。")
            Text("格式与运行限制").font(.headline)
            Text("独立 Bundle 最多 12 MiB。ZIP 最多 20 MiB、256 项，展开后最多 30 MiB，需自带依赖。支持工具、Provider API Key、模型列表、标准 HTTP 和兼容 OAuth。完整 Bun、桌面进程、原生 Node 模块及自定义 Fetch 插件仍需远程实例。")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
        }
        .magpiePage()
        .navigationTitle("插件使用说明")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("完成") { showingHelp = false }
              .accessibilityIdentifier("magpie.plugins.help.dismiss")
          }
        }
      }
      .magpieSheet()
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
    .sheet(isPresented: $showingLocalPluginImporter, onDismiss: {
      model.pluginFilePickerIsVisible = false
      defer { model.advanceIncomingItems() }
      guard let result = pickedPlugin else { return }
      pickedPlugin = nil
      switch result {
      case .success(let urls):
        guard let url = urls.first, url.isFileURL else {
          model.setNotice("未能读取所选插件文件。")
          return
        }
        model.handleIncomingURL(url)
      case .failure(let error):
        if !(error is CancellationError) { model.setNotice("未能读取所选插件文件。") }
      }
    }) {
      NativeDocumentPicker(contentTypes: [.zip, .item], allowsMultipleSelection: false) { result in
        pickedPlugin = result
        showingLocalPluginImporter = false
      }
    }
    .modifier(NativeIncomingPluginModifier(model: model, inPluginsScreen: true))
    .magpieOnChange(of: model.notice != nil && model.pluginScreenIsVisible && !model.incomingSheetActive && !showingHelp, initial: true) { _, visible in
      showingNotice = visible
    }
    .magpieOnChange(of: model.selectedDocumentURL) { _, url in
      if let url, model.pluginScreenIsVisible { shareItem = NativeShareItem(url: url) }
    }
    .sheet(item: $shareItem) { item in
      NativeActivitySheet(items: [item.url])
        .magpieSheet()
        .presentationDetents([.medium, .large])
    }
    .sheet(item: $browserDestination) { item in
      NativeBrowserScreen(url: item.url).ignoresSafeArea()
    }
    .modifier(NativeRootAlertsModifier(model: model, showingNotice: $showingNotice, browserDestination: $browserDestination, inPluginsScreen: true))
  }

  private var localPageUnavailable: some View {
    NativeUnavailableView {
      Label("本机插件页未打开", systemImage: "puzzlepiece.extension")
    } description: {
      Text("当前页面属于远程实例。选择本机模式会尝试启动本地核心，并打开本机 Magpie 原版插件页。")
    } actions: {
      Button("打开本机插件页", action: activateLocalPlugins)
        .buttonStyle(.borderedProminent)
        .disabled(localActivationIsBlocked)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var remoteMode: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        Text("远程插件")
          .font(.title2.weight(.semibold))
        Text("选择已保存的实例，打开该实例的 Magpie 原版插件页。插件管理与执行由远程实例负责；需要有效的 Web 管理凭据。")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal)
      .padding(.top, 8)
      .padding(.bottom, 12)

      if model.remoteConnections.isEmpty {
        NativeUnavailableView(
          "没有已保存的远程实例",
          systemImage: "network",
          description: Text("请先前往“连接”标签添加远程 Magpie，并保存 Web 管理登录链接或密钥。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          Section("远程 Magpie 实例") {
            ForEach(model.remoteConnections) { connection in
              Button {
                guard model.openRemote(connection, requestedView: "plugins") else { return }
                showingRemotePage = true
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(.tint)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(connection.name)
                      .font(.headline)
                      .foregroundStyle(.primary)
                    Text(endpointHost(connection.endpoint))
                      .font(.caption.monospaced())
                      .foregroundStyle(.secondary)
                  }
                  Spacer(minLength: 8)
                  Image(systemName: "arrow.up.right.square")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("magpie.plugins.remote.\(connection.id.uuidString)")
              .accessibilityHint("打开此远程实例的原版插件管理页面")
            }
          }
        }
        .listStyle(.insetGrouped)
        .magpiePage()
      }
    }
  }

  private var localActivationIsBlocked: Bool {
    switch model.localState {
    case .stopping, .failed:
      return true
    case .stopped, .starting, .running:
      return false
    }
  }

  private var localStatusSymbol: String {
    switch model.localState {
    case .stopped:
      return "pause.circle"
    case .starting:
      return NativePalette.startingSymbol
    case .running:
      return "checkmark.circle.fill"
    case .stopping:
      return "stop.circle"
    case .failed:
      return "exclamationmark.triangle"
    }
  }

  private func activateLocalPlugins() {
    switch model.localState {
    case .running:
      openLocalWhenReady = false
      session.openLocalView("plugins")
    case .stopped:
      openLocalWhenReady = true
      model.startLocal()
      if model.localState == .stopped {
        openLocalWhenReady = false
      }
    case .starting:
      openLocalWhenReady = true
    case .stopping:
      model.setNotice("本机服务正在停止，请稍后再切换到本机模式。")
    case .failed:
      model.setNotice("本机核心启动失败。请退出并重新打开 App 后再试。")
    }
  }

  private func endpointHost(_ endpoint: String) -> String {
    URLComponents(string: endpoint)?.host ?? endpoint
  }
}

enum PluginMode: Hashable {
  case local, remote
}

@MainActor
struct NativePluginTools: ToolbarContent {
  @ObservedObject var model: NativeHostModel
  @Binding var mode: PluginMode
  let showHelp: () -> Void
  let openImporter: () -> Void
  let chooseRemote: () -> Void

  var body: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      Picker("插件模式", selection: $mode) {
        Text("本机").tag(PluginMode.local)
        Text("远程实例").tag(PluginMode.remote)
      }
      .pickerStyle(.segmented)
      .frame(idealWidth: 144, maxWidth: 168)
      .accessibilityIdentifier("magpie.plugins.mode")
    }
    if mode == .local {
      ToolbarItem(placement: .topBarLeading) {
        Button(action: showHelp) {
          Label("插件使用说明", systemImage: "info.circle").labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("magpie.plugins.help")
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(action: openImporter) {
          if model.isImportingLocalPlugin {
            ProgressView()
          } else {
            Label("导入插件", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
          }
        }
        .disabled(model.localState != .running || model.isImportingLocalPlugin)
        .accessibilityLabel(model.isImportingLocalPlugin ? "正在校验并打包" : "导入插件")
        .accessibilityIdentifier("magpie.plugins.importLocal")
      }
    }
  }
}
