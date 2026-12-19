import Foundation

enum NativeUpdateError: LocalizedError, Equatable {
  case invalidVersion
  case invalidResponse
  case rateLimited
  case http(Int)

  var errorDescription: String? {
    switch self {
    case .invalidVersion: return "无法识别本机版本号。"
    case .invalidResponse: return "GitHub 返回的版本信息不完整或格式无效，请稍后重试。"
    case .rateLimited: return "GitHub 请求次数已达上限，请稍后再检查。"
    case .http(let status): return "无法获取 GitHub 发布记录（HTTP \(status)），请稍后重试。"
    }
  }
}

struct NativeUpdateClient {
  typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  private struct Record: Decodable {
    let id: Int64
    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let body: String?
    let assets: [NativeUpdatePackage.Asset]

    enum CodingKeys: String, CodingKey {
      case id, draft, prerelease, body, assets
      case tagName = "tag_name"
      case publishedAt = "published_at"
    }
  }

  private let transport: Transport

  init(transport: @escaping Transport = { request in
    try await URLSession.shared.data(for: request)
  }) {
    self.transport = transport
  }

  func releases(after current: NativeUpdateVersion) async throws -> [NativeUpdateRelease] {
    var page: Int = 1
    var seen: Set<Int64> = []
    var results: [NativeUpdateRelease] = []
    var foundVersion: Bool = false
    var invalidTag: Bool = false
    var expectsMore: Bool = false
    let decoder: JSONDecoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    while true {
      try Task.checkCancellation()
      guard let url: URL = URL(string: "https://api.github.com/repos/Zerolost/magpie-ios/releases?per_page=100&page=\(page)") else {
        throw NativeUpdateError.invalidResponse
      }
      var request: URLRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
      request.httpShouldHandleCookies = false
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("Magpie-iOS", forHTTPHeaderField: "User-Agent")
      let (data, response) = try await transport(request)
      try Task.checkCancellation()
      guard let http: HTTPURLResponse = response as? HTTPURLResponse, http.url == url else {
        throw NativeUpdateError.invalidResponse
      }
      if http.statusCode == 429 || (http.statusCode == 403 && (
        http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" ||
        http.value(forHTTPHeaderField: "Retry-After") != nil ||
        String(decoding: data.prefix(2048), as: UTF8.self).localizedCaseInsensitiveContains("rate limit")
      )) {
        throw NativeUpdateError.rateLimited
      }
      guard http.statusCode == 200 else { throw NativeUpdateError.http(http.statusCode) }
      guard let records: [Record] = try? decoder.decode([Record].self, from: data),
            records.count <= 100, !expectsMore || !records.isEmpty else {
        throw NativeUpdateError.invalidResponse
      }
      let previous: Int = seen.count
      for record in records {
        guard record.id > 0 else { throw NativeUpdateError.invalidResponse }
        guard seen.insert(record.id).inserted, !record.draft else { continue }
        guard record.publishedAt != nil else { throw NativeUpdateError.invalidResponse }
        guard let version: NativeUpdateVersion = NativeUpdateVersion(record.tagName) else {
          invalidTag = true
          continue
        }
        foundVersion = true
        guard version > current else { continue }
        results.append(NativeUpdateRelease(
          id: record.id, tag: record.tagName, version: version,
          isPrerelease: record.prerelease || version.isPrerelease,
          notes: record.body ?? "",
          package: NativeUpdatePackage.preferred(in: record.assets, tag: record.tagName)
        ))
      }
      guard records.isEmpty || previous < seen.count else { throw NativeUpdateError.invalidResponse }
      let link: String? = http.value(forHTTPHeaderField: "Link")
      expectsMore = link?.range(of: #";\s*rel\s*=\s*"?next"?(?:\s*[,;]|\s*$)"#, options: [.regularExpression, .caseInsensitive]) != nil
      guard expectsMore || (link == nil && records.count == 100) else { break }
      page += 1
    }
    try Task.checkCancellation()
    guard foundVersion || !invalidTag else { throw NativeUpdateError.invalidResponse }
    return results.sorted { left, right in
      if left.version != right.version { return left.version > right.version }
      if left.isPrerelease != right.isPrerelease { return !left.isPrerelease }
      return left.id > right.id
    }
  }
}
