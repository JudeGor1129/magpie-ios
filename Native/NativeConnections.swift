import Foundation
import Security

struct NativeConnection: Codable, Hashable, Identifiable {
  var id: UUID
  var name: String
  var endpoint: String

  static func visible(_ connections: [NativeConnection], activeID: UUID?, filter: String) -> [NativeConnection] {
    let text: String = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    var rows: [NativeConnection] = connections.filter { connection in
      text.isEmpty || connection.name.localizedCaseInsensitiveContains(text) || NativeEndpointPolicy.displayEndpointLabel(connection.endpoint).localizedCaseInsensitiveContains(text)
    }
    if let index: Int = rows.firstIndex(where: { $0.id == activeID }), index > 0 {
      let active: NativeConnection = rows.remove(at: index)
      rows.insert(active, at: 0)
    }
    return rows
  }

  init(id: UUID = UUID(), name: String, endpoint: String) {
    self.id = id
    self.name = name
    self.endpoint = endpoint
  }
}

enum NativeConnectionStatus: Equatable {
  case idle
  case connecting
  case connected(modelCount: Int?)
  case failed(String)
  case needsGatewayCredential

  var title: String {
    switch self {
    case .idle:
      return "尚未检查"
    case .connecting:
      return "正在检查连接"
    case .connected(let modelCount):
      if let modelCount {
        return "已连接 · \(modelCount) 个模型"
      }
      return "已连接"
    case .failed(let message):
      return message
    case .needsGatewayCredential:
      return "添加网关 API 密钥后即可检查模型。"
    }
  }
}

struct NativeImportPreview: Identifiable {
  var id: UUID = UUID()
  var source: URL
  var name: String
  var preset: String?
  var endpoints: [String]
  var modelNames: [String]
  var containsCredential: Bool
  var rejection: String?
}

struct NativeRemoteSignInPreview: Identifiable {
  var id: UUID = UUID()
  var endpoint: URL
  var webKey: String

  var host: String {
    endpoint.host ?? "远程 Magpie"
  }
}

enum NativeCredentialKind: String {
  case webUI
  case gatewayAPI
}

struct NativeRemoteResult: Sendable {
  var modelCount: Int?
}

enum NativeConnectionError: Error, LocalizedError {
  case invalidName
  case invalidURL
  case insecureRemote
  case keychain
  case missingConnection
  case testMode
  case invalidResponse
  case serverRejected
  case network

  var errorDescription: String? {
    switch self {
    case .invalidName:
      return "请输入连接名称。"
    case .invalidURL:
      return "请输入有效的基础地址，不要包含凭据或查询参数。"
    case .insecureRemote:
      return "远程主机必须使用 HTTPS。HTTP 仅允许回环地址或私有局域网地址。"
    case .keychain:
      return "无法安全保存凭据。"
    case .missingConnection:
      return "此连接已不可用。"
    case .testMode:
      return "UI 测试模式已关闭远程网络。"
    case .invalidResponse:
      return "服务器返回了无效响应。"
    case .serverRejected:
      return "服务器拒绝了连接，请检查访问密钥。"
    case .network:
      return "无法连接到服务器。"
    }
  }
}

struct NativeConnectionRepository {
  private let fileURL: URL

  init(rootURL: URL) {
    fileURL = rootURL.appendingPathComponent("remote-connections.plist", isDirectory: false)
  }

  func load() -> [NativeConnection] {
    guard let data = try? Data(contentsOf: fileURL),
          let values = try? PropertyListDecoder().decode([NativeConnection].self, from: data) else {
      return []
    }
    return values
  }

  func save(_ connections: [NativeConnection]) throws {
    let parent = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let data = try PropertyListEncoder().encode(connections)
    try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}

struct NativeCredentialVault {
  private let service = "ai.usemagpie.ios.remote-connection"

  func read(for id: UUID, kind: NativeCredentialKind) -> String? {
    var query = baseQuery(for: id, kind: kind)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let data = result as? Data,
          let value = String(data: data, encoding: .utf8) else {
      return nil
    }
    return value
  }

  func write(_ value: String, for id: UUID, kind: NativeCredentialKind) throws {
    let data = Data(value.utf8)
    let query = baseQuery(for: id, kind: kind)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    ]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var insert = query
      attributes.forEach { insert[$0.key] = $0.value }
      guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else {
        throw NativeConnectionError.keychain
      }
    } else if status != errSecSuccess {
      throw NativeConnectionError.keychain
    }
  }

  func delete(for id: UUID, kind: NativeCredentialKind) {
    SecItemDelete(baseQuery(for: id, kind: kind) as CFDictionary)
  }

  private func baseQuery(for id: UUID, kind: NativeCredentialKind) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "\(id.uuidString).\(kind.rawValue)"
    ]
  }
}

enum NativeEndpointPolicy {
  static func validatedBaseURL(_ rawValue: String) throws -> URL {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed),
          let scheme = components.scheme?.lowercased(),
          let hostValue = components.host?.lowercased(),
          !hostValue.isEmpty,
          components.user == nil,
          components.password == nil,
          components.query == nil,
          components.fragment == nil,
          components.port.map({ (1...65535).contains($0) }) ?? true else {
      throw NativeConnectionError.invalidURL
    }
    components.scheme = scheme
    components.host = hostValue
    components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if !components.path.isEmpty {
      components.path = "/" + components.path
    }
    guard let url = components.url else {
      throw NativeConnectionError.invalidURL
    }
    if scheme == "https" {
      return url
    }
    guard scheme == "http", isPrivateHost(hostValue) else {
      throw NativeConnectionError.insecureRemote
    }
    return url
  }

  static func parseRemoteSignInLink(_ rawValue: String) throws -> (endpoint: URL, webKey: String) {
    guard let components = URLComponents(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          components.user == nil,
          components.password == nil,
          components.fragment == nil,
          let items = components.queryItems,
          items.count == 1,
          items[0].name == "k",
          let key = items[0].value,
          isValidWebKey(key) else {
      throw NativeConnectionError.invalidURL
    }
    var clean = components
    clean.queryItems = nil
    clean.fragment = nil
    guard let rawEndpoint = clean.url else { throw NativeConnectionError.invalidURL }
    let endpoint = try validatedBaseURL(rawEndpoint.absoluteString)
    return (endpoint, key)
  }

  static func isValidWebKey(_ value: String) -> Bool {
    guard (8...4096).contains(value.utf8.count),
          value.range(of: "^[A-Za-z0-9._~-]+$", options: .regularExpression) != nil else {
      return false
    }
    return true
  }

  static func displayEndpointLabel(_ rawValue: String) -> String {
    guard var components = URLComponents(string: rawValue), components.host != nil else { return "地址无效" }
    components.user = nil
    components.password = nil
    components.query = nil
    components.fragment = nil
    return components.string ?? "地址无效"
  }

  static func isAllowedImportEndpoint(_ rawValue: String) -> Bool {
    guard let components = URLComponents(string: rawValue),
          let scheme = components.scheme?.lowercased(),
          let host = components.host?.lowercased(),
          components.user == nil,
          components.password == nil,
          components.query == nil,
          components.fragment == nil else {
      return false
    }
    if scheme == "https" {
      return true
    }
    return scheme == "http" && isPrivateHost(host)
  }

  private static func isPrivateHost(_ host: String) -> Bool {
    if host == "localhost" || host == "::1" || host == "[::1]" || host.hasSuffix(".local") {
      return true
    }
    let parts: [Substring] = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return false }
    let octets: [UInt8] = parts.compactMap { UInt8($0) }
    guard octets.count == 4 else { return false }
    if octets[0] == 10 || octets[0] == 127 {
      return true
    }
    if octets[0] == 192 && octets[1] == 168 {
      return true
    }
    return octets[0] == 172 && (16...31).contains(Int(octets[1]))
  }
}
