import CryptoKit
import Foundation

struct BackupRemoteSnapshot: Identifiable, Equatable, Sendable {
  let id: String
  let date: Date
  let size: Int64
}

enum BackupRemoteError: LocalizedError, Equatable {
  case configuration, unsafeRepository, conflict, invalidData, invalidFile, network
  case http(Int)

  var errorDescription: String? {
    switch self {
    case .configuration: return "请填写有效的 GitHub 令牌和不含用户名的仓库名。"
    case .unsafeRepository: return "请使用本人名下的专用私有仓库，或填写尚未使用的仓库名。"
    case .conflict: return "远端分支已变更或写入受限，请刷新快照后重试。"
    case .invalidData: return "远端快照格式或完整性校验失败。"
    case .invalidFile: return "备份文件为空、已变化或超过 2 GiB。"
    case .network: return "无法完成 GitHub 请求，请检查网络并刷新快照。"
    case .http(401): return "GitHub 令牌无效或已过期。"
    case .http(403), .http(429): return "GitHub 权限不足或请求受限，请检查权限或稍后重试。"
    case .http(404): return "找不到仓库或快照，请检查仓库名和令牌授权。"
    case .http(422): return "仓库名已被占用或 GitHub 拒绝了写入。"
    case .http(let status): return "GitHub 请求失败（HTTP \(status)）。"
    }
  }
}

private final class BackupSession: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

private final class BackupHTTP: Sendable {
  private let session: URLSession

  init() {
    let config: URLSessionConfiguration = .ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 600
    session = URLSession(configuration: config, delegate: BackupSession(), delegateQueue: nil)
  }

  deinit { session.invalidateAndCancel() }

  func send(_ request: URLRequest, limit: Int) async throws -> (Int, Data) {
    let (url, response): (URL, URLResponse) = try await session.download(for: request)
    defer { try? FileManager.default.removeItem(at: url) }
    guard let http: HTTPURLResponse = response as? HTTPURLResponse, http.url == request.url else {
      throw BackupRemoteError.network
    }
    guard (200...299).contains(http.statusCode) else { return (http.statusCode, Data()) }
    let file: FileHandle = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return (http.statusCode, try file.read(upToCount: limit + 1) ?? Data())
  }
}

struct BackupRemote: Sendable {
  typealias Transport = @Sendable (URLRequest, Int) async throws -> (Int, Data)
  private typealias Failure = BackupRemoteError
  private static let branch: String = "magpie-backups-v1"
  private static let marker: String = "Magpie iOS encrypted backups v1"
  private static let chunk: Int = 8 * 1024 * 1024
  private static let maximum: Int64 = 2 * 1024 * 1024 * 1024
  private let token: String
  private let repository: String
  private let send: Transport

  init(token: String, repository: String) throws {
    let http: BackupHTTP = BackupHTTP()
    try self.init(token: token, repository: repository) { request, limit in
      try await http.send(request, limit: limit)
    }
  }

  init(token: String, repository: String, send: @escaping Transport) throws {
    guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }),
          Self.validName(repository), !repository.lowercased().hasSuffix(".git") else { throw Failure.configuration }
    self.token = token
    self.repository = repository
    self.send = send
  }

  private static func validName(_ name: String) -> Bool {
    (1...100).contains(name.utf8.count) && ![".", ".."].contains(name) && name.allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
    }
  }

  private static func validHash(_ value: String, length: Int = 40) -> Bool {
    value.utf8.count == length && value.allSatisfy { $0.isASCII && $0.isHexDigit }
  }

  private static func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil,
                       raw: Bool = false, limit: Int = 2_097_152) async throws -> Data {
    try Task.checkCancellation()
    guard let url: URL = URL(string: "https://api.github.com" + path), url.host == "api.github.com" else {
      throw Failure.configuration
    }
    var request: URLRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
    request.httpMethod = method
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("Magpie-iOS", forHTTPHeaderField: "User-Agent")
    request.setValue(raw ? "application/vnd.github.raw+json" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
    if let body: [String: Any] = body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
    }
    let response: (Int, Data)
    do {
      response = try await send(request, limit)
    } catch {
      if Task.isCancelled || error is CancellationError { throw CancellationError() }
      throw Failure.network
    }
    try Task.checkCancellation()
    guard (200...299).contains(response.0) else { throw Failure.http(response.0) }
    guard response.1.count <= limit else { throw Failure.invalidData }
    return response.1
  }

  private func decode<T: Decodable>(_ bytes: Data) throws -> T {
    let decoder: JSONDecoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do { return try decoder.decode(T.self, from: bytes) } catch { throw Failure.invalidData }
  }

  private struct User: Decodable, Equatable {
    let login: String
    let id: Int64
    let type: String
  }

  private struct Repository: Decodable {
    let id: Int64
    let name: String
    let owner: User
    let `private`: Bool
    let visibility: String
    let description: String?
    let fork: Bool
    let archived: Bool
    let disabled: Bool
    let default_branch: String

    var path: String { "/repos/\(owner.login)/\(name)" }
  }

  private struct ObjectID: Decodable { let sha: String }
  private struct Reference: Decodable {
    let ref: String
    let object: ObjectID
  }
  private struct Branch: Decodable {
    let name: String
    let commit: ObjectID
  }
  private struct Entry: Decodable {
    let path: String
    let sha: String
    let type: String
    let mode: String
  }
  private struct Tree: Decodable {
    let sha: String
    let truncated: Bool
    let tree: [Entry]
  }
  private struct InitialCommit: Decodable {
    let parents: [ObjectID]
    let tree: ObjectID
  }

  private func validate(_ repo: Repository, owner: User) throws {
    guard repo.id > 0, repo.owner == owner, repo.private, repo.visibility == "private",
          Self.validName(repo.name), repo.name.lowercased() == repository.lowercased(),
          !repo.fork, !repo.archived, !repo.disabled, repo.description == Self.marker,
          repo.default_branch != Self.branch else { throw Failure.unsafeRepository }
  }

  private func open(create: Bool) async throws -> Repository {
    let owner: User = try decode(await request("/user"))
    guard owner.id > 0, owner.type == "User", Self.validName(owner.login) else { throw Failure.unsafeRepository }
    let repo: Repository
    do {
      repo = try decode(await request("/repos/\(owner.login)/\(repository)"))
    } catch Failure.http(404) where create {
      repo = try decode(await request("/user/repos", method: "POST", body: [
        "name": repository, "private": true, "auto_init": true, "description": Self.marker
      ]))
    }
    try validate(repo, owner: owner)
    return repo
  }

  private func recheck(_ repo: Repository) async throws {
    let current: Repository = try decode(await request(repo.path))
    try validate(current, owner: repo.owner)
    guard current.id == repo.id, current.default_branch == repo.default_branch else { throw Failure.unsafeRepository }
  }

  private func tree(_ sha: String, in repo: Repository) async throws -> [String: String] {
    guard Self.validHash(sha) else { throw Failure.invalidData }
    let result: Tree = try decode(await request(repo.path + "/git/trees/" + sha))
    guard result.sha == sha, !result.truncated else { throw Failure.invalidData }
    var files: [String: String] = [:]
    for entry: Entry in result.tree {
      guard entry.type == "blob", entry.mode == "100644", Self.validHash(entry.sha),
            files[entry.path] == nil else { throw Failure.invalidData }
      files[entry.path] = entry.sha
    }
    return files
  }

  private func head(_ repo: Repository, forUpload: Bool) async throws -> String? {
    let branches: [Branch] = try decode(await request(repo.path + "/branches?per_page=3"))
    guard let initial: Branch = branches.first(where: { $0.name == repo.default_branch }),
          Self.validHash(initial.commit.sha) else { throw Failure.unsafeRepository }
    let backup: Branch? = branches.first { $0.name == Self.branch }
    guard branches.count == (backup == nil ? 1 : 2) else { throw Failure.unsafeRepository }
    if forUpload {
      let commit: InitialCommit = try decode(await request(repo.path + "/git/commits/" + initial.commit.sha))
      guard commit.parents.isEmpty,
            try await tree(commit.tree.sha, in: repo).keys.sorted() == ["README.md"] else {
        throw Failure.unsafeRepository
      }
    }
    guard let id: String = backup?.commit.sha else { return nil }
    guard Self.validHash(id) else { throw Failure.invalidData }
    return id
  }

  private struct Commit: Decodable {
    struct Details: Decodable {
      struct Time: Decodable { let date: Date }
      let message: String
      let committer: Time
      let tree: ObjectID
    }
    let sha: String
    let commit: Details
    let parents: [ObjectID]
  }

  private struct Record {
    let snapshot: BackupRemoteSnapshot
    let tree: String
    let digest: String
  }

  private func history(_ repo: Repository, head: String, until target: String? = nil) async throws -> [Record] {
    var records: [Record] = []
    var expected: String = head
    var page: Int = 1
    while true {
      let path: String = repo.path + "/commits?sha=\(head)&per_page=100&page=\(page)"
      let commits: [Commit] = try decode(await request(path, limit: 8_388_608))
      for item: Commit in commits {
        let fields: [String] = item.commit.message.trimmingCharacters(in: .newlines).components(separatedBy: " ")
        guard item.sha == expected, item.parents.count <= 1, fields.count == 3, fields[0] == Self.branch,
              let size: Int64 = Int64(fields[1]), (1...Self.maximum).contains(size),
              Self.validHash(fields[2], length: 64), Self.validHash(item.commit.tree.sha) else {
          throw Failure.invalidData
        }
        let snapshot: BackupRemoteSnapshot = BackupRemoteSnapshot(id: item.sha, date: item.commit.committer.date, size: size)
        records.append(Record(snapshot: snapshot, tree: item.commit.tree.sha, digest: fields[2]))
        if item.sha == target || item.parents.isEmpty { return records }
        expected = item.parents[0].sha
        guard Self.validHash(expected) else { throw Failure.invalidData }
      }
      guard commits.count == 100 else { throw Failure.invalidData }
      page += 1
    }
  }

  func snapshots() async throws -> [BackupRemoteSnapshot] {
    let repo: Repository = try await open(create: false)
    guard let tip: String = try await head(repo, forUpload: false) else { return [] }
    let items: [Record] = try await history(repo, head: tip)
    try await recheck(repo)
    return items.map(\.snapshot)
  }

  private struct Manifest: Codable {
    let version: Int
    let repository: Int64
    let size: Int64
    let sha256: String
    let parts: [String]
  }

  private func load(_ record: Record, from repo: Repository) async throws -> (Manifest, [String]) {
    let files: [String: String] = try await tree(record.tree, in: repo)
    let count: Int = (Int(record.snapshot.size) + Self.chunk - 1) / Self.chunk
    guard files.count == count + 1, let id: String = files["manifest.json"] else { throw Failure.invalidData }
    let bytes: Data = try await request(repo.path + "/git/blobs/" + id, raw: true, limit: 65536)
    guard Self.hex(SHA256.hash(data: bytes)) == record.digest else { throw Failure.invalidData }
    let manifest: Manifest = try decode(bytes)
    guard manifest.version == 1, manifest.repository == repo.id, manifest.size == record.snapshot.size,
          manifest.parts.count == count, Self.validHash(manifest.sha256, length: 64) else { throw Failure.invalidData }
    let ids: [String] = try (0..<count).map { index in
      guard let sha: String = files["part-\(index)"], Self.validHash(manifest.parts[index], length: 64) else {
        throw Failure.invalidData
      }
      return sha
    }
    return (manifest, ids)
  }

  private func post(_ path: String, body: [String: Any], in repo: Repository) async throws -> String {
    try await recheck(repo)
    let result: ObjectID = try decode(await request(repo.path + "/git/" + path, method: "POST", body: body))
    guard Self.validHash(result.sha) else { throw Failure.invalidData }
    return result.sha
  }

  private func blob(_ bytes: Data, path: String, in repo: Repository) async throws -> [String: String] {
    let id: String = try await post("blobs", body: ["encoding": "base64", "content": bytes.base64EncodedString()], in: repo)
    return ["path": path, "mode": "100644", "type": "blob", "sha": id]
  }

  private func publish(_ id: String, parent: String?, in repo: Repository) async throws {
    guard try await head(repo, forUpload: true) == parent else { throw Failure.conflict }
    try await recheck(repo)
    let ref: String = "refs/heads/" + Self.branch
    let result: Reference
    do {
      if parent == nil {
        result = try decode(await request(repo.path + "/git/refs", method: "POST", body: ["ref": ref, "sha": id]))
      } else {
        result = try decode(await request(repo.path + "/git/" + ref, method: "PATCH", body: ["force": false, "sha": id]))
      }
    } catch Failure.http(409), Failure.http(422) {
      throw Failure.conflict
    }
    guard result.ref == ref, result.object.sha == id else { throw Failure.conflict }
    try await recheck(repo)
  }

  func upload(file: URL) async throws -> String {
    try Task.checkCancellation()
    guard file.isFileURL, try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw Failure.invalidFile
    }
    let input: FileHandle = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    let length: UInt64 = try input.seekToEnd()
    guard length > 0, length <= UInt64(Self.maximum) else { throw Failure.invalidFile }
    try input.seek(toOffset: 0)
    let repo: Repository = try await open(create: true)
    let parent: String? = try await head(repo, forUpload: true)
    if let tip: String = parent {
      guard let record: Record = try await history(repo, head: tip, until: tip).first else { throw Failure.invalidData }
      _ = try await load(record, from: repo)
    }
    var hash: SHA256 = SHA256()
    var parts: [String] = []
    var files: [[String: String]] = []
    var remaining: Int = Int(length)
    while remaining > 0 {
      try Task.checkCancellation()
      let count: Int = min(remaining, Self.chunk)
      guard let bytes: Data = try input.read(upToCount: count), bytes.count == count else { throw Failure.invalidFile }
      hash.update(data: bytes)
      files.append(try await blob(bytes, path: "part-\(parts.count)", in: repo))
      parts.append(Self.hex(SHA256.hash(data: bytes)))
      remaining -= count
    }
    guard try input.seekToEnd() == length else { throw Failure.invalidFile }
    let manifest: Manifest = Manifest(version: 1, repository: repo.id, size: Int64(length),
                                      sha256: Self.hex(hash.finalize()), parts: parts)
    let data: Data = try JSONEncoder().encode(manifest)
    files.append(try await blob(data, path: "manifest.json", in: repo))
    let root: String = try await post("trees", body: ["tree": files], in: repo)
    let message: String = "\(Self.branch) \(length) \(Self.hex(SHA256.hash(data: data)))"
    let parents: [String] = parent.map { [$0] } ?? []
    let id: String = try await post("commits", body: ["tree": root, "parents": parents, "message": message], in: repo)
    try await publish(id, parent: parent, in: repo)
    return id
  }

  func download(_ snapshot: BackupRemoteSnapshot, to file: URL) async throws {
    guard file.isFileURL, Self.validHash(snapshot.id), (1...Self.maximum).contains(snapshot.size) else {
      throw Failure.invalidData
    }
    let repo: Repository = try await open(create: false)
    guard let tip: String = try await head(repo, forUpload: false),
          let record: Record = try await history(repo, head: tip, until: snapshot.id).last,
          record.snapshot == snapshot else { throw Failure.invalidData }
    let (manifest, ids): (Manifest, [String]) = try await load(record, from: repo)
    let temporary: URL = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
    try Data().write(to: temporary, options: .withoutOverwriting)
    let manager: FileManager = .default
    defer { try? manager.removeItem(at: temporary) }
    let output: FileHandle = try FileHandle(forWritingTo: temporary)
    var closed: Bool = false
    defer { if !closed { try? output.close() } }
    var hash: SHA256 = SHA256()
    var remaining: Int = Int(snapshot.size)
    for (index, sha) in ids.enumerated() {
      try await recheck(repo)
      let count: Int = min(Self.chunk, remaining)
      let data: Data = try await request(repo.path + "/git/blobs/" + sha, raw: true, limit: count)
      guard data.count == count, Self.hex(SHA256.hash(data: data)) == manifest.parts[index] else {
        throw Failure.invalidData
      }
      hash.update(data: data)
      try output.write(contentsOf: data)
      remaining -= data.count
    }
    guard remaining == 0, Self.hex(hash.finalize()) == manifest.sha256 else { throw Failure.invalidData }
    try output.close()
    closed = true
    try await recheck(repo)
    try Task.checkCancellation()
    if manager.fileExists(atPath: file.path) {
      guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.invalidFile }
      _ = try manager.replaceItemAt(file, withItemAt: temporary, options: .usingNewMetadataOnly)
    } else {
      try manager.moveItem(at: temporary, to: file)
    }
  }
}
