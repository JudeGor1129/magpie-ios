import AuthenticationServices
import Foundation
import SafariServices
import SwiftUI
import UIKit

struct NativeBrowserDestination: Identifiable {
  let id = UUID()
  let url: URL
}

enum NativeBrowserURLPolicy {
  private static let maximumURLLength = 8192

  static func webURL(from rawValue: String) -> URL? {
    var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty,
          value.utf8.count <= maximumURLLength,
          !containsUnsafeCharacters(value) else {
      return nil
    }
    if !value.contains("://") {
      if hasUnsupportedScheme(value) {
        return nil
      }
      value = "https://" + value
    }
    guard let components = URLComponents(string: value),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = components.host,
          !host.isEmpty,
          components.user == nil,
          components.password == nil,
          components.port.map({ (1...65535).contains($0) }) ?? true,
          let url = components.url,
          url.host != nil else {
      return nil
    }
    return url
  }

  static func webURL(from url: URL) -> URL? {
    webURL(from: url.absoluteString)
  }

  static func externalDestination(from url: URL) -> URL? {
    if let webURL = webURL(from: url) {
      return webURL
    }
    guard url.absoluteString.utf8.count <= maximumURLLength,
          !containsUnsafeCharacters(url.absoluteString),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.user == nil,
          components.password == nil,
          components.fragment == nil else {
      return nil
    }
    switch components.scheme?.lowercased() {
    case "mailto":
      guard components.host == nil, !components.path.isEmpty else { return nil }
      return url
    case "tel":
      guard components.host == nil, !components.path.isEmpty else { return nil }
      return url
    default:
      return nil
    }
  }

  static func safeHostLabel(for url: URL?) -> String? {
    guard let url, let validated = webURL(from: url), let host = validated.host else { return nil }
    return host
  }

  private static func hasUnsupportedScheme(_ value: String) -> Bool {
    guard let colon = value.firstIndex(of: ":") else { return false }
    let prefix = value[..<colon]
    let suffix = value[value.index(after: colon)...]
    let isScheme = prefix.range(of: "^[A-Za-z][A-Za-z0-9+.-]*$", options: .regularExpression) != nil
    if !isScheme { return false }
    let isHostAndPort = suffix.range(of: "^[0-9]+(?:[/?#].*)?$", options: .regularExpression) != nil
    return !isHostAndPort
  }

  private static func containsUnsafeCharacters(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
  }
}

struct NativeBrowserScreen: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> SFSafariViewController {
    let controller = SFSafariViewController(url: url)
    controller.dismissButtonStyle = .close
    controller.preferredControlTintColor = .systemIndigo
    return controller
  }

  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct NativeBrowserStartScreen: View {
  @Environment(\.dismiss) private var dismiss
  @FocusState private var addressFieldFocused: Bool
  @State private var address = ""
  @State private var destination: NativeBrowserDestination?
  @State private var validationMessage: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          VStack(alignment: .leading, spacing: 10) {
            Label("输入网址", systemImage: "globe")
              .font(.headline)
            TextField("https://example.com", text: $address)
              .keyboardType(.URL)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.go)
              .focused($addressFieldFocused)
              .onSubmit(openInAppBrowser)
              .padding(14)
              .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
              .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                  .stroke(Color(uiColor: .separator).opacity(0.4), lineWidth: 0.5)
              }
              .accessibilityIdentifier("magpie.browser.address")
            if let validationMessage {
              Text(validationMessage)
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("magpie.browser.validation")
            }
          }
          .padding(16)
          .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

          VStack(alignment: .leading, spacing: 12) {
            Button(action: openInAppBrowser) {
              Label("在 Magpie 内置浏览器打开", systemImage: "safari")
                .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("magpie.browser.openInApp")

            Button(action: openInSystemBrowser) {
              Label("用系统默认浏览器打开", systemImage: "arrow.up.right.square")
                .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("magpie.browser.openInSystem")
          }

          Label("普通网页通过 iOS Safari 界面显示。Magpie 无法读取 Safari 的 Cookie、历史记录或网页数据；网站登录状态由 iOS 按系统机制处理。", systemImage: "hand.raised.fill")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(16)
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle("浏览网页")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("完成") { dismiss() }
        }
      }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
    .sheet(item: $destination) { item in
      NativeBrowserScreen(url: item.url)
        .ignoresSafeArea()
    }
  }

  private func openInAppBrowser() {
    guard let url = NativeBrowserURLPolicy.webURL(from: address) else {
      validationMessage = "请输入有效的 HTTP 或 HTTPS 网址；不支持本地文件或其他链接类型。"
      return
    }
    addressFieldFocused = false
    validationMessage = url.scheme?.lowercased() == "http" ? "HTTP 连接未加密，请确认你信任此地址。" : nil
    destination = NativeBrowserDestination(url: url)
  }

  private func openInSystemBrowser() {
    guard let url = NativeBrowserURLPolicy.webURL(from: address) else {
      validationMessage = "请输入有效的 HTTP 或 HTTPS 网址；不支持本地文件或其他链接类型。"
      return
    }
    addressFieldFocused = false
    validationMessage = nil
    UIApplication.shared.open(url, options: [:])
  }
}
