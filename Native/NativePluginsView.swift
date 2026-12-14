import SwiftUI
import UniformTypeIdentifiers

struct NativePluginSource {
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
  @Environment(\.dismiss) private var dismiss
  @State private var selectedMode: PluginMode = .local
  @State private var showingRemotePage = false
  @State private var showingLocalPluginImporter = false
  @State private var openLocalWhenReady = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Picker("插件模式", selection: $selectedMode) {
          Text("本机").tag(PluginMode.local)
          Text("远程实例").tag(PluginMode.remote)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("magpie.plugins.mode")
        Button("完成") { dismiss() }
          .font(.subheadline.weight(.semibold))
          .accessibilityIdentifier("magpie.plugins.dismiss")
      }
      .padding(.horizontal)
      .padding(.top, 8)
      .padding(.bottom, 8)

      if selectedMode == .local {
        localMode
      } else {
        remoteMode
      }
    }
    .magpieSheet()
    .onAppear {
      selectedMode = model.pageIsRemote ? .remote : .local
      if !model.pageIsRemote {
        activateLocalPlugins()
      }
    }
    .onChange(of: model.pageIsRemote) { _, isRemote in
      selectedMode = isRemote ? .remote : .local
      if !isRemote {
        showingRemotePage = false
      }
    }
    .onChange(of: selectedMode) { _, mode in
      if mode == .local {
        activateLocalPlugins()
      }
    }
    .onChange(of: model.localState) { _, state in
      guard openLocalWhenReady else { return }
      switch state {
      case .running:
        openLocalWhenReady = false
        model.openLocalView("plugins")
      case .failed:
        openLocalWhenReady = false
      case .stopped, .starting, .stopping:
        break
      }
    }
    .sheet(isPresented: $showingRemotePage) {
      NativeWebScreen(model: model, requestedView: "plugins")
    }
    .fileImporter(isPresented: $showingLocalPluginImporter, allowedContentTypes: [.zip, .item]) { result in
      switch result {
      case .success(let url):
        importLocalPluginFile(url)
      case .failure:
        model.setNotice("未能读取所选插件文件。")
      }
    }
  }

  private func importLocalPluginFile(_ url: URL) {
    guard model.localState == .running else {
      model.setNotice("请先启动本机 Magpie 服务，再导入插件。")
      return
    }
    guard url.startAccessingSecurityScopedResource() else {
      model.setNotice("无法获得所选文件的读取权限。")
      return
    }
    defer { url.stopAccessingSecurityScopedResource() }
    if url.pathExtension.lowercased() == "zip" || NativePluginBundlePolicy.isStandalone(url.lastPathComponent) {
      importLocalPluginBundleFile(url)
      return
    }
    do {
      try NativePluginFilePolicy.validateFilename(url.lastPathComponent)
      let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
      if let fileSize = resourceValues?.fileSize, fileSize > NativePluginFilePolicy.maximumByteCount {
        throw NativePluginFileError.tooLarge
      }
      let handle: FileHandle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var data: Data = Data()
      while data.count <= NativePluginFilePolicy.maximumByteCount {
        let remaining: Int = NativePluginFilePolicy.maximumByteCount + 1 - data.count
        guard let chunk: Data = try handle.read(upToCount: remaining), !chunk.isEmpty else { break }
        data.append(chunk)
      }
      let plugin: NativePluginSource = try NativePluginFilePolicy.decode(fileName: url.lastPathComponent, data: data)
      model.importLocalPlugin(name: plugin.fileName, source: plugin.source)
    } catch let error as NativePluginFileError {
      model.setNotice(error.localizedDescription)
    } catch {
      model.setNotice("无法读取所选插件文件。")
    }
  }

  private func importLocalPluginBundleFile(_ url: URL) {
    do {
      let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
      if let fileSize = resourceValues?.fileSize, fileSize > NativePluginBundlePolicy.maximumArchiveByteCount {
        throw NativePluginBundleError.tooLarge
      }
      let handle: FileHandle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var data: Data = Data()
      while data.count <= NativePluginBundlePolicy.maximumArchiveByteCount {
        let remaining = NativePluginBundlePolicy.maximumArchiveByteCount + 1 - data.count
        guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else { break }
        data.append(chunk)
      }
      try NativePluginBundlePolicy.validate(fileName: url.lastPathComponent, data: data)
      model.importLocalPluginBundle(data: data, fileName: url.lastPathComponent)
    } catch let error as NativePluginBundleError {
      model.setNotice(error.localizedDescription)
    } catch {
      model.setNotice("无法读取插件 ZIP 文件。")
    }
  }

  private var localMode: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 8) {
        Label(model.localState.title, systemImage: localStatusSymbol)
          .font(.subheadline.weight(.semibold))
          .accessibilityIdentifier("magpie.plugins.localStatus")
        Text("支持 JS/TS 工具、Bun 请求钩子、.bundle、*.bundle.js 和包含 package.json 的 ZIP。仅导入可信来源。")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
          Button {
            showingLocalPluginImporter = true
          } label: {
            Label("导入插件", systemImage: "square.and.arrow.down")
          }
          .buttonStyle(.bordered)
          .disabled(model.localState != .running || model.isImportingLocalPlugin)
          .accessibilityIdentifier("magpie.plugins.importLocal")
          if model.isImportingLocalPlugin {
            ProgressView("正在校验并打包")
              .font(.caption)
          }
        }
        Text("独立 Bundle 最多 12 MiB。ZIP 最多 20 MiB、256 项，展开后最多 30 MiB，需自带依赖。支持工具、API Key、模型列表和标准 HTTP 请求。OAuth、交互式认证、自定义 Fetch 和完整 Bun 运行时需用远程实例。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .background(NativePalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .padding(.horizontal)
      .padding(.bottom, 8)

      if model.pageIsRemote {
        localPageUnavailable
      } else {
        NativeWebScreen(model: model, requestedView: "plugins")
      }
    }
  }

  private var localPageUnavailable: some View {
    ContentUnavailableView {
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
        ContentUnavailableView(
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
      return "arrow.trianglehead.2.clockwise"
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
      model.openLocalView("plugins")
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

  private enum PluginMode: Hashable {
    case local
    case remote
  }
}
