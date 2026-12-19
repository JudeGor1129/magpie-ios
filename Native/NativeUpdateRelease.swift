import Foundation

struct NativeUpdateVersion: Comparable, Sendable {
  private let core: [String]
  private let prerelease: [String]

  var isPrerelease: Bool { !prerelease.isEmpty }

  init?(_ tag: String) {
    let pattern: String = #"\A[vV]?(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?\z"#
    guard tag.range(of: pattern, options: .regularExpression) != nil else { return nil }
    let version: Substring = tag.dropFirst(tag.first == "v" || tag.first == "V" ? 1 : 0).prefix { $0 != "+" }
    let parts: [Substring] = version.split(separator: "-", maxSplits: 1)
    core = parts[0].split(separator: ".").map(String.init)
    prerelease = parts.count == 2 ? parts[1].split(separator: ".").map(String.init) : []
    if prerelease.contains(where: { $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber) }) { return nil }
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    for (left, right) in zip(lhs.core, rhs.core) where left != right {
      return numberLess(left, right)
    }
    if lhs.isPrerelease != rhs.isPrerelease { return lhs.isPrerelease }
    for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
      let numericLeft: Bool = left.allSatisfy(\.isNumber)
      let numericRight: Bool = right.allSatisfy(\.isNumber)
      if numericLeft != numericRight { return numericLeft }
      return numericLeft ? numberLess(left, right) : left < right
    }
    return lhs.prerelease.count < rhs.prerelease.count
  }

  private static func numberLess(_ left: String, _ right: String) -> Bool {
    left.count == right.count ? left < right : left.count < right.count
  }
}

struct NativeUpdateRelease: Identifiable, Sendable {
  let id: Int64
  let tag: String
  let version: NativeUpdateVersion
  let isPrerelease: Bool
  let notes: String
  let package: NativeUpdatePackage?
}

struct NativeUpdatePackage: Sendable {
  struct Asset: Decodable, Sendable {
    let name: String
    let state: String
    let size: Int64
    let browserDownloadURL: String
    let digest: String?

    enum CodingKeys: String, CodingKey {
      case name, state, size, digest
      case browserDownloadURL = "browser_download_url"
    }
  }

  let name: String
  let download: URL
  let importURL: URL
  let sha256: String?

  static func preferred(in assets: [Asset], tag: String) -> Self? {
    guard !assets.isEmpty, NativeUpdateVersion(tag) != nil else { return nil }
    return assets.compactMap { Self(asset: $0, tag: tag) }.max { $0.priority < $1.priority }
  }

  private var priority: Int {
    let file: String = name.lowercased()
    var score: Int = file.hasPrefix("magpie") ? 16 : 0
    if file.hasSuffix(".ipa") { score += 8 }
    if file.hasPrefix("magpiefull") || file.hasPrefix("magpie-full") { score += 4 }
    if file.contains("unsigned") { score += 2 }
    if sha256 != nil { score += 1 }
    return score
  }

  private init?(asset: Asset, tag: String) {
    let prefix: String = "https://github.com/Zerolost/magpie-ios/releases/download/"
    let raw: String = asset.browserDownloadURL
    guard asset.state == "uploaded", asset.size > 0,
          asset.name.range(of: #"\A[a-zA-Z0-9][a-zA-Z0-9._+ -]*\.t?ipa\z"#, options: [.regularExpression, .caseInsensitive]) != nil,
          raw.hasPrefix(prefix), !raw.contains(where: { "?#\\".contains($0) || $0.isWhitespace }),
          let url: URL = URL(string: raw), url.absoluteString == raw else { return nil }
    let components: [Substring] = raw.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
    guard components.count == 2, String(components[0]).removingPercentEncoding == tag,
          String(components[1]).removingPercentEncoding == asset.name else { return nil }

    var items: [URLQueryItem] = [URLQueryItem(name: "url", value: raw), URLQueryItem(name: "name", value: asset.name)]
    if let digest: String = asset.digest {
      guard digest.range(of: #"\Asha256:[a-fA-F0-9]{64}\z"#, options: .regularExpression) != nil else { return nil }
      let value: String = String(digest.dropFirst(7)).lowercased()
      sha256 = value
      items.append(URLQueryItem(name: "sha256", value: value))
    } else {
      sha256 = nil
    }
    var link: URLComponents = URLComponents()
    link.scheme = "loadcontroller"
    link.host = "import"
    link.queryItems = items
    link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let destination: URL = link.url else { return nil }
    name = asset.name
    download = url
    importURL = destination
  }
}
