import Combine
import Foundation
import SwiftUI

private struct NativeWebShareError: Error, ExpressibleByStringLiteral {
  let message: String

  init(stringLiteral value: String) {
    message = value
  }
}

struct NativeWebShareInfo: Decodable, Equatable {
  var enabled = false
  var host = ""
  var port = 3426
  var addresses: [String] = []
  var lanURL = ""
  var webKey = ""
  var caFingerprint = ""
  var caCertificate = ""
  var error = ""

  private enum CodingKeys: String, CodingKey {
    case enabled, host, port, addresses, lanURL, webKey, caFingerprint, caCertificate, error
  }

  init() {}

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
    port = try values.decodeIfPresent(Int.self, forKey: .port) ?? 3426
    addresses = try values.decodeIfPresent([String].self, forKey: .addresses) ?? []
    lanURL = try values.decodeIfPresent(String.self, forKey: .lanURL) ?? ""
    webKey = try values.decodeIfPresent(String.self, forKey: .webKey) ?? ""
    caFingerprint = try values.decodeIfPresent(String.self, forKey: .caFingerprint) ?? ""
    caCertificate = try values.decodeIfPresent(String.self, forKey: .caCertificate) ?? ""
    error = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
  }
}

@MainActor
final class NativeWebShareModel: ObservableObject {
  @Published private(set) var info = NativeWebShareInfo()
  @Published private(set) var revealedWebKey: String?
  @Published private(set) var isConfiguring = false

  private let worker = DispatchQueue(label: "ai.usemagpie.ios.web-share", qos: .userInitiated)
  private var requestGeneration: Int = 0
  private var keyGeneration: Int = 0

  func reset() {
    requestGeneration += 1
    isConfiguring = false
    hideKey()
    info = NativeWebShareInfo()
  }

  func hideKey() {
    keyGeneration += 1
    revealedWebKey = nil
  }

  func refreshIfEnabled() {
    if info.enabled { refresh() }
  }

  func refresh(revealKey: Bool = false) {
    guard !isConfiguring else { return }
    requestGeneration += 1
    let generation: Int = requestGeneration
    hideKey()
    let visibility: Int = keyGeneration
    worker.async { [weak self] in
      let result = Self.read(reveal: revealKey)
      Task { @MainActor [weak self] in
        guard let self, generation == self.requestGeneration, !self.isConfiguring else { return }
        switch result {
        case .success(let response):
          self.apply(response, reveal: revealKey && self.keyGeneration == visibility)
        case .failure(let error):
          self.info.error = error.message
        }
      }
    }
  }

  func apply(_ response: NativeWebShareInfo, reveal: Bool) {
    var updated: NativeWebShareInfo = response
    updated.webKey = ""
    info = updated
    revealedWebKey = reveal && response.enabled && !response.webKey.isEmpty ? response.webKey : nil
  }

  func configure(host: String, port: String, enabled: Bool, rotate: Bool = false) {
    guard !isConfiguring else { return }
    isConfiguring = true
    requestGeneration += 1
    let generation: Int = requestGeneration
    hideKey()
    worker.async { [weak self] in
      let result = Self.set(host: host, port: port, enabled: enabled, rotate: rotate)
      Task { @MainActor [weak self] in
        guard let self, generation == self.requestGeneration else { return }
        self.isConfiguring = false
        switch result {
        case .success(let info): self.apply(info, reveal: false)
        case .failure(let error): self.info.error = error.message
        }
        self.onConfigurationFinished?()
      }
    }
  }

  var onConfigurationFinished: (() -> Void)?

  func webShareCACertificateFile() -> URL? {
    guard !info.caCertificate.isEmpty else { return nil }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("Magpie-Web-Share-CA-\(UUID().uuidString).crt")
    do {
      try Data(info.caCertificate.utf8).write(to: url, options: .atomic)
      return url
    } catch {
      info.error = "无法准备网页共享 TLS 证书文件。"
      return nil
    }
  }

  private nonisolated static func read(reveal: Bool) -> Result<NativeWebShareInfo, NativeWebShareError> {
    guard let response = MagpieWebShareInfo(reveal ? 1 : 0) else {
      return .failure("无法读取网页共享状态。")
    }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let info = try? JSONDecoder().decode(NativeWebShareInfo.self, from: data) else {
      return .failure("网页共享服务返回了无效状态。")
    }
    return .success(info)
  }

  private nonisolated static func set(host: String, port: String, enabled: Bool, rotate: Bool) -> Result<NativeWebShareInfo, NativeWebShareError> {
    let response = host.withCString { hostPointer in
      port.withCString { portPointer in
        MagpieSetWebShare(hostPointer, portPointer, CInt(enabled ? 1 : 0), CInt(rotate ? 1 : 0))
      }
    }
    guard let response else { return .failure("网页共享设置没有返回结果。") }
    defer { MagpieFree(response) }
    guard let data = String(cString: response).data(using: .utf8),
          let info = try? JSONDecoder().decode(NativeWebShareInfo.self, from: data) else {
      return .failure("网页共享设置返回了无效结果。")
    }
    return .success(info)
  }
}
