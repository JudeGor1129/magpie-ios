import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct NativeWebScreen: View {
  @ObservedObject var model: NativeHostModel
  var requestedView: String
  var onOpenPlugins: (() -> Void)? = nil

  @State private var showingBrowser = false

  var body: some View {
    NavigationStack {
      ZStack {
        NativeWebAppearance.background.ignoresSafeArea()
        if model.pageURL != nil {
          NativeMagpieWebView(model: model)
            .id(model.pageDataStoreIdentifier)
            .accessibilityIdentifier("magpie.web")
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
            .background(NativeWebAppearance.background)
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
      .navigationTitle(requestedView == "plugins" ? "插件" : "Magpie")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          VStack(spacing: 1) {
            Text(requestedView == "plugins" ? "插件" : "Magpie")
              .font(.headline)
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
        ToolbarItem(placement: .topBarLeading) {
          Menu {
            Section("切换实例") {
              Button("本机 Magpie") {
                model.openLocalView(requestedView)
              }
              ForEach(model.remoteConnections) { connection in
                Button(connection.name) {
                  _ = model.openRemote(connection, requestedView: requestedView)
                }
              }
            }
            Section("浏览") {
              Button {
                showingBrowser = true
              } label: {
                Label("内置浏览器", systemImage: "safari")
              }
              .accessibilityIdentifier("magpie.web.browser")
            }
            Section("Magpie 页面") {
              Button("智能体") { model.openWebView("agents") }
              Button("会话") { model.openWebView("sessions") }
              Button("资源库") { model.openWebView("library") }
              Button("脱敏") { model.openWebView("masking") }
              Button("插件管理与运行") {
                if let onOpenPlugins {
                  onOpenPlugins()
                } else {
                  model.openWebView("plugins")
                }
              }
              .accessibilityIdentifier("magpie.web.plugins")
              Button("供应商") { model.openWebView("providers") }
              Button("路由") { model.openWebView("routing") }
              Button("用量") { model.openWebView("usage") }
              Button("网关") { model.openWebView("gateway") }
              Button("制品") { model.openWebView("artifacts") }
            }
          } label: {
            HStack(spacing: 3) {
              Text(model.pageIsRemote ? "远程" : "本机")
                .font(.subheadline.weight(.medium))
              Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
          }
          .accessibilityLabel(model.pageIsRemote ? "远程实例，切换实例与页面" : "本机，切换实例与页面")
          .accessibilityIdentifier("magpie.web.instanceMenu")
        }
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
      .toolbarBackground(NativeWebAppearance.background, for: .navigationBar, .tabBar)
      .toolbarBackground(.visible, for: .navigationBar, .tabBar)
      .sheet(isPresented: $showingBrowser) {
        NativeBrowserStartScreen()
          .presentationDetents([.large])
          .presentationDragIndicator(.visible)
      }
    }
    .accessibilityIdentifier("magpie.web")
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

private enum NativeWebAppearance {
  static var background: Color {
    Color(uiColor: .secondarySystemBackground)
  }
}

private struct NativeMagpieWebView: UIViewRepresentable {
  @ObservedObject var model: NativeHostModel
  private static let nativeShellScript = """
  (() => {
    const root = document.documentElement;
    if (!root || root.querySelector('#magpie-ios-native-shell')) return;
    const style = document.createElement('style');
    style.id = 'magpie-ios-native-shell';
    style.textContent = `
      body.web .top .brand { display: none !important; }
      @media (max-width: 760px), (pointer: coarse) and (max-width: 1024px) and (max-height: 500px) {
        body.web:not(.panel):not(.side-nav) { --tabbar: 0px !important; padding-bottom: 12px !important; }
        body.web:not(.panel):not(.side-nav) .top {
          height: auto !important; min-height: 0 !important; gap: 6px 8px !important;
          padding: 6px max(10px, env(safe-area-inset-right)) 6px max(10px, env(safe-area-inset-left)) !important;
        }
        body.web:not(.panel):not(.side-nav) .top #nav {
          position: relative !important; z-index: 1 !important; left: auto !important; right: auto !important;
          top: auto !important; bottom: auto !important; transform: none !important; order: 99;
          flex: 0 0 100% !important; width: 100% !important; min-width: 0 !important; max-width: 100% !important;
          height: 48px !important; padding: 2px 4px !important; gap: 3px !important;
          overflow-x: auto !important; overflow-y: hidden !important; flex-wrap: nowrap !important;
          border: .5px solid var(--line) !important; border-radius: 12px !important;
          background: color-mix(in srgb, var(--bg) 88%, transparent) !important;
          -webkit-backdrop-filter: none !important; backdrop-filter: none !important;
        }
        body.web:not(.panel):not(.side-nav) .top #nav > button {
          display: inline-flex !important; flex: 0 0 auto !important; width: auto !important;
          min-width: max-content !important; height: 44px !important; padding: 0 12px !important;
          flex-direction: row !important; justify-content: center !important; gap: 6px !important;
          border-radius: 9px !important; font-size: 13px !important; line-height: 1.25 !important;
        }
        body.web:not(.panel):not(.side-nav) .top #nav .nav-ic {
          display: block !important; flex: none !important; width: 16px !important; height: 16px !important;
        }
        body.web:not(.panel):not(.side-nav) .top #nav > button > span {
          display: inline-block !important; max-width: none !important; overflow: visible !important;
          text-overflow: clip !important; white-space: nowrap !important;
        }
      }
    `;
    root.appendChild(style);
  })();
  """

  func makeCoordinator() -> Coordinator {
    Coordinator(model: model)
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
    configuration.userContentController.addUserScript(WKUserScript(source: Self.nativeShellScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.allowsBackForwardNavigationGestures = true
    webView.scrollView.contentInsetAdjustmentBehavior = .automatic
    webView.isOpaque = false
    webView.backgroundColor = .systemBackground
    context.coordinator.attach(webView)
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    context.coordinator.update(url: model.pageURL, reloadRevision: model.pageReloadRevision)
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, UIDocumentPickerDelegate, UINavigationControllerDelegate {
    private weak var model: NativeHostModel?
    private weak var webView: WKWebView?
    private var progressObservation: NSKeyValueObservation?
    private var lastRequestedURL: URL?
    private var lastReloadRevision = -1
    private var pendingOpenPanel: (([URL]?) -> Void)?
    private var activeDownloadURLs: Set<URL> = []

    init(model: NativeHostModel) {
      self.model = model
    }

    func attach(_ webView: WKWebView) {
      self.webView = webView
      progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] view, _ in
        Task { @MainActor [weak self] in
          self?.model?.pageProgressDidChange(view.estimatedProgress)
        }
      }
    }

    func update(url: URL?, reloadRevision: Int) {
      guard let webView else { return }
      guard let url else { return }
      if lastRequestedURL != url || lastReloadRevision != reloadRevision {
        lastRequestedURL = url
        lastReloadRevision = reloadRevision
        model?.pageDidStart()
        webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
      }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      model?.pageDidFail(NSError(domain: "MagpieWebContent", code: 1))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      model?.pageDidStart()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      model?.pageDidFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      model?.pageDidFail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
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
