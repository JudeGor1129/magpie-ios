import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct NativeWebScreen: View {
  @ObservedObject var model: NativeHostModel
  var requestedView: String
  var onOpenPlugins: (() -> Void)? = nil
  var pluginTools: NativePluginTools? = nil

  @State private var immersive = false
  @State private var showingBrowser: Bool = false
  @State private var showingContinuation: Bool = false
  @State private var showingUsage: Bool = false
  @State private var openDetailedUsage: Bool = false
  @StateObject private var pageControls = NativePageControls()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selection: NativePageCommand? {
    hasPageFailure ? nil : pageControls.selection(for: model)
  }

  private var pageTitle: String {
    selection?.title ?? (requestedView == "plugins" ? "插件" : "Magpie")
  }

  private var navigationAnimation: Animation? {
    reduceMotion ? nil : .smooth(duration: 0.24)
  }

  var body: some View {
    NavigationStack {
      ZStack {
        NativePalette.background.ignoresSafeArea()
        if model.pageURL != nil {
          GeometryReader { area in
            NativeMagpieWebView(model: model, pageControls: pageControls, inPlugins: pluginTools != nil)
              .id(model.pageDataStoreIdentifier)
              .frame(width: area.size.width, height: area.size.height)
              .accessibilityIdentifier("magpie.web")
          }
          .magpieWebEdges()
          if hasPageFailure {
            ContentUnavailableView {
              Label("页面未能加载", systemImage: "exclamationmark.triangle")
            } description: {
              Text(model.pageMessage)
            } actions: {
              Button("重试") { model.reloadPage() }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("magpie.web.retry")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(NativePalette.background)
          }
        } else {
          ContentUnavailableView {
            if model.pageIsLoading {
              ProgressView()
              Text("正在启动 Magpie")
            } else {
              Label("Magpie", systemImage: "bird")
            }
          } description: {
            Text(model.pageMessage)
          } actions: {
            EmptyView()
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("magpie.web")
        }
      }
      .navigationTitle(pageTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        instanceMenu
        if let pluginTools {
          pluginTools
        } else {
          pageHeading
          reloadTool
        }
      }
      .toolbar(immersive ? .hidden : .automatic, for: .navigationBar, .tabBar)
      .overlay(alignment: .topTrailing) {
        if immersive {
          Button {
            withAnimation(navigationAnimation) { immersive = false }
          } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
              .frame(width: 44, height: 44)
              .contentShape(Circle())
              .magpieFloatingControl()
          }
          .accessibilityLabel("退出全屏")
          .accessibilityIdentifier("magpie.web.exitFullscreen")
          .padding(8)
          .transition(.scale.combined(with: .opacity))
        }
      }
      .sheet(isPresented: $showingContinuation) {
        NavigationStack {
          Form {
            Toggle("后台继续处理", isOn: $model.backgroundGraceEnabled)
            NativeGatewayContinuationRow(continuation: model.gatewayContinuation, enabled: model.backgroundGraceEnabled && model.localState == .running && !model.isUITest)
          }
          .magpiePage()
          .navigationTitle("锁屏处理")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("完成") { showingContinuation = false }
            }
          }
        }
        .magpieSheet()
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large])
      }
      .sheet(isPresented: $showingBrowser) {
        NativeBrowserStartScreen()
          .magpieSheet()
          .presentationDetents([.large])
          .presentationDragIndicator(.visible)
      }
      .sheet(isPresented: $showingUsage, onDismiss: {
        if openDetailedUsage {
          openDetailedUsage = false
          pageControls.perform(.usage, model: model)
        }
      }) {
        NativeUsageSummary(model: model, controls: pageControls, showDetails: {
          openDetailedUsage = true
          showingUsage = false
        })
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
      }
    }
    .accessibilityIdentifier("magpie.web")
  }

  private var pageHeading: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      VStack(spacing: 1) {
        Text(pageTitle)
          .font(.headline)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .contentTransition(.opacity)
          .animation(navigationAnimation, value: pageTitle)
          .accessibilityIdentifier("magpie.web.pageTitle")
          .accessibilityAddTraits(.isHeader)
        HStack(spacing: 4) {
          Circle()
            .fill(statusColor)
            .frame(width: 5, height: 5)
            .accessibilityHidden(true)
          Text(model.currentPageStatus)
            .accessibilityIdentifier("magpie.web.serviceStatus")
            .layoutPriority(1)
          Text("·")
            .accessibilityHidden(true)
          Text(pageStatusSummary)
            .foregroundStyle(hasPageFailure ? Color.red : Color.secondary)
            .accessibilityLabel(model.pageMessage)
            .accessibilityIdentifier("magpie.web.pageStatus")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
      }
      .accessibilityElement(children: .contain)
    }
  }

  private var reloadTool: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button {
        model.reloadPage()
      } label: {
        Group {
          if model.pageIsLoading {
            ProgressView()
          } else {
            Image(systemName: "arrow.clockwise")
          }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
      }
      .accessibilityLabel("刷新")
      .accessibilityValue(model.pageIsLoading ? "正在加载" : "")
      .accessibilityIdentifier("magpie.web.refresh")
      .disabled(model.pageURL == nil || model.pageIsLoading)
    }
  }

  private var instanceMenu: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Menu {
        if let pluginTools {
          Section("\(pageTitle) · \(model.instanceLabel) · \(model.currentPageStatus)") {
            Button {
              model.reloadPage()
            } label: {
              Label("刷新网页", systemImage: "arrow.clockwise")
            }
            .disabled(model.pageURL == nil || model.pageIsLoading)
            .accessibilityIdentifier("magpie.web.refresh")
            if model.pageIsRemote {
              Button(action: pluginTools.chooseRemote) {
                Label("选择远程实例", systemImage: "network")
              }
            }
          }
        }
        Section("切换实例") {
          Button {
            if model.pageIsRemote || hasPageFailure { model.openLocalView(requestedView) }
          } label: {
            Label("本机 Magpie", systemImage: model.pageIsRemote ? "iphone" : "checkmark")
          }
          ForEach(NativeConnection.visible(model.remoteConnections, activeID: model.pageDataStoreIdentifier, filter: "")) { connection in
            Button {
              if connection.id != model.pageDataStoreIdentifier || hasPageFailure {
                _ = model.openRemote(connection, requestedView: requestedView)
              }
            } label: {
              Label(connection.name, systemImage: connection.id == model.pageDataStoreIdentifier ? "checkmark" : "network")
            }
          }
        }
        Section("常用") {
          Button {
            withAnimation(navigationAnimation) { immersive = true }
          } label: {
            Label("全屏浏览", systemImage: "arrow.up.left.and.arrow.down.right")
          }
          .accessibilityIdentifier("magpie.web.enterFullscreen")
          Button {
            showingUsage = true
          } label: {
            Label("用量速览", systemImage: "chart.bar.xaxis")
          }
          .disabled(model.pageURL == nil || model.pageIsLoading || hasPageFailure)
          .accessibilityIdentifier("magpie.web.usageSummary")
          if #available(iOS 26.0, *), !model.pageIsRemote {
            Button {
              showingContinuation = true
            } label: {
              Label("锁屏处理", systemImage: "lock.iphone")
            }
            .accessibilityIdentifier("magpie.web.continuation")
          }
          Button {
            pageControls.perform(.refresh, model: model)
          } label: {
            Label("刷新当前页数据", systemImage: "arrow.clockwise")
          }
          .disabled(model.pageURL == nil || model.pageIsLoading)
          .accessibilityIdentifier("magpie.web.refreshData")
          Button {
            pageControls.perform(.search, model: model)
          } label: {
            Label("查找设置", systemImage: "magnifyingglass")
          }
          .disabled(model.pageURL == nil || model.pageIsLoading)
          Button {
            pageControls.perform(.back, model: model)
          } label: {
            Label(NativePageCommand.back.title, systemImage: "chevron.backward")
          }
          .disabled(model.pageURL == nil || model.pageIsLoading)
          .accessibilityIdentifier("magpie.web.back")
          Button {
            showingBrowser = true
          } label: {
            Label("内置浏览器", systemImage: "safari")
          }
          .accessibilityIdentifier("magpie.web.browser")
        }
        Section("页面") {
          ForEach(NativePageCommand.pages(isRemote: model.pageIsRemote), id: \.self) { page in
            pageButton(page)
          }
          pageButton(.settings)
        }
      } label: {
        if pluginTools != nil {
          Image(systemName: "ellipsis")
            .overlay(alignment: .topTrailing) {
              Circle().fill(statusColor).frame(width: 6, height: 6).offset(x: 4, y: -6)
            }
        } else {
          instanceLabel
        }
      }
      .accessibilityLabel("\(model.instanceLabel)，切换实例与页面")
      .accessibilityValue("\(pageTitle)，\(model.currentPageStatus)，\(pageStatusSummary)")
      .accessibilityIdentifier("magpie.web.instanceMenu")
    }
  }

  private var instanceLabel: some View {
    HStack(spacing: 3) {
      Text(model.instanceLabel)
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: 80, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      Image(systemName: "chevron.down")
        .font(.caption2.weight(.semibold))
    }
    .frame(minWidth: 44, minHeight: 44)
    .contentShape(Rectangle())
  }

  private func pageButton(_ page: NativePageCommand) -> some View {
    let selected = selection == page
    let title = page == .plugins ? "插件管理与运行" : page.title
    return Button {
      if page == .plugins, let onOpenPlugins {
        onOpenPlugins()
      } else {
        pageControls.perform(page, model: model)
      }
    } label: {
      if selected {
        Label(title, systemImage: "checkmark")
      } else {
        Text(title)
      }
    }
    .disabled(page != .plugins && (model.pageURL == nil || model.pageIsLoading))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("magpie.web.\(page.rawValue)")
  }

  private var hasPageFailure: Bool {
    !model.pageIsLoading && model.pageMessage.contains("无法加载")
  }

  private var pageStatusSummary: String {
    if model.pageIsLoading { return "加载中" }
    if hasPageFailure { return "加载失败" }
    if model.pageURL == nil { return "未连接" }
    return "已加载"
  }

  private var statusColor: Color {
    if hasPageFailure { return .red }
    if model.pageIsRemote { return model.pageIsLoading ? .orange : .blue }
    return localStatusColor
  }

  private var localStatusColor: Color {
    switch model.localState {
    case .running:
      return .green
    case .starting, .stopping:
      return .orange
    case .stopped:
      return .secondary
    case .failed:
      return .red
    }
  }
}

private struct NativeMagpieWebView: UIViewRepresentable {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var pageControls: NativePageControls
  let inPlugins: Bool
  private static let nativeShellScript = NativePageControls.shellScript

  func makeCoordinator() -> Coordinator {
    Coordinator(model: model, pageControls: pageControls, inPlugins: inPlugins)
  }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    if #available(iOS 17.0, *), let identifier = model.pageDataStoreIdentifier {
      configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
    } else {
      configuration.websiteDataStore = .default()
    }
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let scripts: WKUserContentController = configuration.userContentController
    scripts.addUserScript(WKUserScript(source: Self.nativeShellScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
    scripts.add(context.coordinator, contentWorld: .defaultClient, name: NativePageTheme.channel)
    scripts.add(context.coordinator, contentWorld: .defaultClient, name: NativePageControls.channel)
    scripts.addUserScript(WKUserScript(source: NativePageControls.navigationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    scripts.addUserScript(WKUserScript(source: NativePageTheme.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.allowsBackForwardNavigationGestures = true
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
    webView.scrollView.keyboardDismissMode = .interactive
    webView.isOpaque = false
    webView.backgroundColor = NativePalette.uiBackground
    webView.scrollView.backgroundColor = NativePalette.uiBackground
    webView.underPageBackgroundColor = NativePalette.uiBackground
    context.coordinator.attach(webView)
    pageControls.webView = webView
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    guard inPlugins == model.pluginScreenIsVisible else { return }
    context.coordinator.update(url: model.pageURL, reloadRevision: model.pageReloadRevision)
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    let scripts = webView.configuration.userContentController
    scripts.removeScriptMessageHandler(forName: NativePageTheme.channel, contentWorld: .defaultClient)
    scripts.removeScriptMessageHandler(forName: NativePageControls.channel, contentWorld: .defaultClient)
    coordinator.firstFrame.detach()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, UIDocumentPickerDelegate, UINavigationControllerDelegate {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
      guard isActive, message.frameInfo.isMainFrame, let model, let view = webView,
            message.webView === view, pageControls?.webView === view,
            instance == model.pageDataStoreIdentifier,
            let url = message.frameInfo.request.url, isTrustedOrigin(url),
            let raw = message.body as? String else { return }
      if message.name == NativePageControls.channel {
        pageControls?.display(raw, in: model)
      } else if message.name == NativePageTheme.channel, let theme = NativePageTheme(rawValue: raw) {
        model.applyPageTheme(theme)
      }
    }

    let firstFrame: NativeFirstFrame = NativeFirstFrame()
    private var recoveredTermination: Bool = false
    private weak var model: NativeHostModel?
    private weak var webView: WKWebView?
    private var progressObservation: NSKeyValueObservation?
    private var lastRequestedURL: URL?
    private var lastReloadRevision = -1
    private var canRefresh = false
    private var pendingOpenPanel: (([URL]?) -> Void)?
    private var activeDownloadURLs: Set<URL> = []

    private weak var pageControls: NativePageControls?
    private let instance: UUID?

    private let inPlugins: Bool

    init(model: NativeHostModel, pageControls: NativePageControls, inPlugins: Bool) {
      self.inPlugins = inPlugins
      self.model = model
      self.pageControls = pageControls
      instance = model.pageDataStoreIdentifier
    }

    func attach(_ webView: WKWebView) {
      self.webView = webView
      firstFrame.attach(webView)
      progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] view, _ in
        Task { @MainActor [weak self] in
          guard self?.isActive == true else { return }
          self?.model?.pageProgressDidChange(view.estimatedProgress)
        }
      }
    }

    func update(url: URL?, reloadRevision: Int) {
      guard let webView, let url, instance == model?.pageDataStoreIdentifier,
            lastRequestedURL != url || lastReloadRevision != reloadRevision else { return }
      let refreshing = lastRequestedURL == url && canRefresh
      lastRequestedURL = url
      lastReloadRevision = reloadRevision
      model?.pageDidStart()
      if refreshing, let current = webView.url, isTrustedOrigin(current),
         NativeUsageEndpoint(current) == NativeUsageEndpoint(url), webView.reload() != nil { return }
      webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      guard isActive, self.webView === webView, let model else { return }
      firstFrame.protect()
      guard !recoveredTermination else {
        model.pageDidFail(NSError(domain: "MagpieWebContent", code: 1))
        return
      }
      recoveredTermination = true
      model.recoverTerminatedPage()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      guard isActive else { return }
      canRefresh = false
      firstFrame.beginNavigation()
      model?.pageDidStart()
    }

    private var isActive: Bool {
      guard let webView, let model else { return false }
      return inPlugins == model.pluginScreenIsVisible && pageControls?.webView === webView && instance == model.pageDataStoreIdentifier
        && lastRequestedURL == model.pageURL && lastReloadRevision == model.pageReloadRevision
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard isActive else { return }
      canRefresh = true
      recoveredTermination = false
      firstFrame.revealWhenPainted()
      model?.pageDidFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      guard isActive else { return }
      model?.pageDidFail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
      guard isActive else { return }
      model?.pageDidFail(error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard let url = navigationAction.request.url else {
        decisionHandler(.cancel)
        return
      }
      if url.scheme?.lowercased() == "magpie" {
        model?.handleIncomingURL(url)
        decisionHandler(.cancel)
        return
      }
      if isTrustedOrigin(url) {
        decisionHandler(.allow)
        return
      }
      if navigationAction.targetFrame?.isMainFrame == false {
        if url.scheme?.lowercased() == "https" {
          decisionHandler(.allow)
        } else {
          decisionHandler(.cancel)
        }
        return
      }
      model?.requestExternalURL(url)
      decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
      if navigationResponse.canShowMIMEType {
        decisionHandler(.allow)
      } else if #available(iOS 14.5, *) {
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
      }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
      download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
      download.delegate = self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
      if let url = navigationAction.request.url {
        if url.scheme?.lowercased() == "magpie" {
          model?.handleIncomingURL(url)
        } else {
          model?.requestExternalURL(url)
        }
      }
      return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
      presentMessage(title: "Magpie 页面", message: Self.safeScriptMessage(message), buttons: [("知道了", .default)], completion: { _ in completionHandler() })
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
      presentMessage(title: "确认", message: Self.safeScriptMessage(message), buttons: [("取消", .cancel), ("知道了", .default)], completion: { index in completionHandler(index == 1) })
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
      let alert = UIAlertController(title: "Magpie 页面", message: Self.safeScriptMessage(prompt), preferredStyle: .alert)
      alert.addTextField { field in
        field.text = defaultText
        field.clearButtonMode = .whileEditing
      }
      alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
      alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
      topViewController()?.present(alert, animated: true)
    }

    @available(iOS 15.0, *)
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
      let host = origin.host.isEmpty ? "此页面" : origin.host
      let title: String
      switch type {
      case .camera:
        title = "允许“\(host)”使用相机？"
      case .microphone:
        title = "允许“\(host)”使用麦克风？"
      case .cameraAndMicrophone:
        title = "允许“\(host)”使用相机和麦克风？"
      @unknown default:
        decisionHandler(.deny)
        return
      }
      let alert = UIAlertController(title: title, message: "只有在你确认且 iOS 授权后才会处理此请求。", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "拒绝", style: .cancel) { _ in decisionHandler(.deny) })
      alert.addAction(UIAlertAction(title: "允许", style: .default) { _ in
        self.requestCapturePermission(type: type) { granted in
          decisionHandler(granted ? .grant : .deny)
        }
      })
      topViewController()?.present(alert, animated: true)
    }

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
      guard isTrustedOrigin(frame.securityOrigin) else {
        completionHandler(nil)
        return
      }
      pendingOpenPanel = completionHandler
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
      picker.allowsMultipleSelection = parameters.allowsMultipleSelection
      picker.delegate = self
      topViewController()?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      let completion = pendingOpenPanel
      pendingOpenPanel = nil
      completion?(urls)
      if let url = urls.first {
        model?.selectDocument(.success([url]))
      }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      let completion = pendingOpenPanel
      pendingOpenPanel = nil
      completion?(nil)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
      let safeName = Self.safeFilename(suggestedFilename)
      let downloads = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MagpieDownloads", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        var destination = downloads.appendingPathComponent(safeName, isDirectory: false)
        if FileManager.default.fileExists(atPath: destination.path) {
          destination = downloads.appendingPathComponent(UUID().uuidString + "-" + safeName, isDirectory: false)
        }
        activeDownloadURLs.insert(destination)
        completionHandler(destination)
      } catch {
        completionHandler(nil)
        model?.setNotice("无法准备下载位置。")
      }
    }

    func downloadDidFinish(_ download: WKDownload) {
      guard let destination = activeDownloadURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
        model?.setNotice("下载已完成，但找不到文件。")
        return
      }
      activeDownloadURLs.remove(destination)
      model?.shareDownloadedFile(destination)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
      model?.setNotice("下载失败，未分享文件。")
    }

    private func isTrustedOrigin(_ url: URL) -> Bool {
      guard let current = model?.pageURL,
            let lhs = URLComponents(url: current, resolvingAgainstBaseURL: false),
            let rhs = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return false
      }
      return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
        && lhs.host?.lowercased() == rhs.host?.lowercased()
        && effectivePort(lhs) == effectivePort(rhs)
    }

    private func isTrustedOrigin(_ origin: WKSecurityOrigin) -> Bool {
      guard let current = model?.pageURL else { return false }
      let currentPort = current.port ?? (current.scheme?.lowercased() == "https" ? 443 : 80)
      return origin.host.lowercased() == current.host?.lowercased() && origin.port == currentPort
    }

    private func effectivePort(_ components: URLComponents) -> Int? {
      if let port = components.port { return port }
      return components.scheme?.lowercased() == "https" ? 443 : 80
    }

    private func presentMessage(title: String, message: String, buttons: [(String, UIAlertAction.Style)], completion: @escaping (Int) -> Void) {
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for (index, item) in buttons.enumerated() {
        alert.addAction(UIAlertAction(title: item.0, style: item.1) { _ in completion(index) })
      }
      topViewController()?.present(alert, animated: true)
    }

    private func requestCapturePermission(type: WKMediaCaptureType, completion: @escaping (Bool) -> Void) {
      let types: [AVMediaType]
      switch type {
      case .camera:
        types = [.video]
      case .microphone:
        types = [.audio]
      case .cameraAndMicrophone:
        types = [.video, .audio]
      @unknown default:
        completion(false)
        return
      }
      requestCapturePermission(types: types, index: 0, granted: true, completion: completion)
    }

    private func requestCapturePermission(types: [AVMediaType], index: Int, granted: Bool, completion: @escaping (Bool) -> Void) {
      guard index < types.count else {
        completion(granted)
        return
      }
      let type = types[index]
      switch AVCaptureDevice.authorizationStatus(for: type) {
      case .authorized:
        requestCapturePermission(types: types, index: index + 1, granted: granted, completion: completion)
      case .notDetermined:
        AVCaptureDevice.requestAccess(for: type) { allowed in
          Task { @MainActor in
            self.requestCapturePermission(types: types, index: index + 1, granted: granted && allowed, completion: completion)
          }
        }
      case .denied, .restricted:
        completion(false)
      @unknown default:
        completion(false)
      }
    }

    private func topViewController() -> UIViewController? {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let root = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
      var current = root
      while let presented = current?.presentedViewController {
        current = presented
      }
      return current
    }

    private static func safeScriptMessage(_ value: String) -> String {
      let clipped = String(value.prefix(1000))
      guard let expression = try? NSRegularExpression(pattern: "(?i)([?&]k=)[^&#\\s]+") else { return clipped }
      let range = NSRange(clipped.startIndex..<clipped.endIndex, in: clipped)
      return expression.stringByReplacingMatches(in: clipped, range: range, withTemplate: "$1[redacted]")
    }

    private static func safeFilename(_ value: String) -> String {
      let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
      let cleaned = String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      return cleaned.isEmpty ? "magpie-download" : String(cleaned.prefix(120))
    }
  }
}
