import Foundation
import XCTest
@testable import Magpie

private actor BackupGit {
  enum Mode { case ready, missing, wrongOwner, publicRepo, unrelated, extraFile, changed, conflict, damaged, cancelled, redirect }
  private typealias JSON = [String: Any]
  private var mode: Mode = .ready
  private var blobs: [String: Data] = [:]
  private var trees: [String: [[String: String]]] = [:]
  private var commits: [JSON] = []
  private var tip: String?
  private let base: String = "/repos/test/vault"
  private let branch: String = "magpie-backups-v1"
  private let owner: JSON = ["login": "test", "type": "User", "id": 42]
  private(set) var writes: Int = 0

  func set(_ value: Mode) { mode = value }

  private func id(_ number: Int) -> String { String(format: "%040x", number) }

  private func commit(_ sha: String, parent: String?, tree: String, message: String) -> JSON {
    let details: JSON = ["message": message, "tree": ["sha": tree], "committer": ["date": "2025-10-04T10:15:00Z"]]
    let parents: [[String: String]] = parent.map { [["sha": $0]] } ?? []
    return ["sha": sha, "parents": parents, "commit": details]
  }

  func seedHistory() {
    for number: Int in 1...101 {
      let message: String = "\(branch) 1 " + String(repeating: "a", count: 64)
      commits.insert(commit(id(number), parent: tip, tree: id(500), message: message), at: 0)
      tip = id(number)
    }
  }

  func respond(_ request: URLRequest) throws -> (Int, Data) {
    let url: URL = try XCTUnwrap(request.url)
    XCTAssertEqual(url.scheme, "https")
    XCTAssertEqual(url.host, "api.github.com")
    XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    let method: String = request.httpMethod ?? "GET"
    if method != "GET" { writes += 1 }
    let path: String = url.path
    let body: JSON = try request.httpBody.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? JSON) } ?? [:]
    func json(_ value: Any) throws -> (Int, Data) { (200, try JSONSerialization.data(withJSONObject: value)) }
    if mode == .redirect { return (307, Data()) }
    if path == "/user" { return try json(owner) }
    if path == base || path == "/user/repos" {
      if path == "/user/repos" {
        XCTAssertEqual(method, "POST")
        XCTAssertEqual(mode, .missing)
        XCTAssertEqual(body["private"] as? Bool, true)
        XCTAssertEqual(body["auto_init"] as? Bool, true)
        XCTAssertEqual(body["description"] as? String, "Magpie iOS encrypted backups v1")
        mode = .ready
      }
      if mode == .missing { return (404, Data()) }
      let isPrivate: Bool = mode != .publicRepo && !(mode == .changed && writes > 0)
      var user: JSON = owner
      if mode == .wrongOwner { user["id"] = 17 }
      let description: String = mode == .unrelated ? "other" : "Magpie iOS encrypted backups v1"
      let repo: JSON = ["id": 91, "owner": user, "name": "vault", "private": isPrivate, "visibility": "private",
                        "default_branch": "main", "fork": false, "archived": false, "disabled": false, "description": description]
      return try json(repo)
    }
    let git: String = base + "/git/"
    switch path {
    case base + "/branches":
      var branches: [JSON] = [["name": "main", "commit": ["sha": id(1)]]]
      if let sha: String = tip { branches.append(["name": branch, "commit": ["sha": sha]]) }
      return try json(branches)
    case base + "/commits":
      let page: Int = url.query?.hasSuffix("&page=2") == true ? 2 : 1
      XCTAssertEqual(url.query, "sha=\(tip ?? "")&per_page=100&page=\(page)")
      return try json(Array(commits.dropFirst((page - 1) * 100).prefix(100)))
    case git + "commits/" + id(1):
      return try json(["parents": [], "tree": ["sha": id(2)]] as JSON)
    case git + "trees":
      let sha: String = id(writes + 100)
      trees[sha] = try XCTUnwrap(body["tree"] as? [[String: String]])
      return try json(["sha": sha])
    case git + "blobs":
      let sha: String = id(writes + 100)
      let content: String = try XCTUnwrap(body["content"] as? String)
      blobs[sha] = try XCTUnwrap(Data(base64Encoded: content))
      return try json(["sha": sha])
    case git + "commits":
      let sha: String = id(writes + 100)
      XCTAssertEqual(body["parents"] as? [String], tip.map { [$0] } ?? [])
      let tree: String = try XCTUnwrap(body["tree"] as? String)
      let message: String = try XCTUnwrap(body["message"] as? String)
      commits.insert(commit(sha, parent: tip, tree: tree, message: message), at: 0)
      return try json(["sha": sha])
    case git + "refs", git + "refs/heads/" + branch:
      if tip == nil {
        XCTAssertEqual(method, "POST")
        XCTAssertEqual(body["ref"] as? String, "refs/heads/" + branch)
      } else {
        XCTAssertEqual(method, "PATCH")
        XCTAssertEqual(body["force"] as? Bool, false)
      }
      if mode == .conflict { return (422, Data()) }
      let sha: String = try XCTUnwrap(body["sha"] as? String)
      tip = sha
      return try json(["ref": "refs/heads/" + branch, "object": ["sha": sha]] as JSON)
    default:
      let sha: String = url.lastPathComponent
      if path.hasPrefix(git + "trees/") {
        let name: String = mode == .extraFile ? "app.swift" : "README.md"
        let initial: [[String: String]] = [["path": name, "sha": id(3), "mode": "100644", "type": "blob"]]
        let entries: [[String: String]] = sha == id(2) ? initial : (try XCTUnwrap(trees[sha]))
        return try json(["tree": entries, "truncated": false, "sha": sha] as JSON)
      }
      XCTAssertTrue(path.hasPrefix(git + "blobs/"))
      XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github.raw+json")
      var data: Data = try XCTUnwrap(blobs[sha])
      if data.count == 3 {
        if mode == .damaged { data[0] ^= 1 }
        if mode == .cancelled { throw CancellationError() }
      }
      return (200, data)
    }
  }
}

final class BackupRemoteTests: XCTestCase {
  private func remote(_ git: BackupGit) throws -> BackupRemote {
    try BackupRemote(token: "fixture", repository: "vault") { request, _ in try await git.respond(request) }
  }

  private func source(_ data: Data = Data([1, 2, 3])) throws -> URL {
    let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    let file: URL = directory.appendingPathComponent("encrypted")
    try data.write(to: file)
    return file
  }

  func testOnlyBareRepositoryNamesAndSafeHeaders() {
    for name: String in ["", ".", "..", "user/vault", "vault.git", "vault?x", "%2f", String(repeating: "a", count: 101)] {
      XCTAssertThrowsError(try BackupRemote(token: "fixture", repository: name))
    }
    XCTAssertThrowsError(try BackupRemote(token: "fixture\r\nX: x", repository: "vault"))
  }

  func testInvalidSizesRejectedLocally() async throws {
    let client: BackupRemote = try BackupRemote(token: "fixture", repository: "vault") { _, _ in
      XCTFail("Invalid sizes must not reach the network")
      return (500, Data())
    }
    let file: URL = try source(Data())
    do {
      _ = try await client.upload(file: file)
      XCTFail("Empty ciphertext accepted")
    } catch BackupRemoteError.invalidFile {}
    for size: Int64 in [0, 2_147_483_649] {
      let item: BackupRemoteSnapshot = BackupRemoteSnapshot(id: String(repeating: "a", count: 40), date: Date(), size: size)
      do {
        try await client.download(item, to: file)
        XCTFail("Invalid size accepted")
      } catch BackupRemoteError.invalidData {}
    }
  }

  func testCreateAndAppendThenRestoreOldMultiPartSnapshot() async throws {
    let git: BackupGit = BackupGit()
    let client: BackupRemote = try remote(git)
    await git.set(.missing)
    let bytes: Data = Data(repeating: 17, count: 8 * 1024 * 1024 + 3)
    let first: String = try await client.upload(file: source(bytes))
    let next: String = try await client.upload(file: source())
    let list: [BackupRemoteSnapshot] = try await client.snapshots()
    XCTAssertEqual(list.map(\.id), [next, first])
    let oldest: BackupRemoteSnapshot = try XCTUnwrap(list.last)
    XCTAssertEqual(oldest.size, Int64(bytes.count))
    let destination: URL = try source().appendingPathExtension("download")
    try await client.download(oldest, to: destination)
    XCTAssertEqual(try Data(contentsOf: destination), bytes)
  }

  func testPinnedHistoryBeyondOnePage() async throws {
    let git: BackupGit = BackupGit()
    await git.seedHistory()
    let list: [BackupRemoteSnapshot] = try await remote(git).snapshots()
    XCTAssertEqual(list.count, 101)
    XCTAssertEqual(list.last?.id, String(format: "%040x", 1))
  }

  func testRefusalsBeforeAnyMutation() async throws {
    let git: BackupGit = BackupGit()
    let client: BackupRemote = try remote(git)
    let file: URL = try source()
    for mode: BackupGit.Mode in [.wrongOwner, .publicRepo, .unrelated, .extraFile, .redirect] {
      await git.set(mode)
      do {
        _ = try await client.upload(file: file)
        XCTFail("Unexpected upload")
      } catch let error as BackupRemoteError {
        XCTAssertEqual(error, mode == .redirect ? .http(307) : .unsafeRepository)
      }
    }
    await git.set(.missing)
    do {
      _ = try await client.snapshots()
      XCTFail("Listing must not initialize a repository")
    } catch BackupRemoteError.http(404) {}
    let count: Int = await git.writes
    XCTAssertEqual(count, 0)
  }

  func testPrivacyChangeStopsBeforeManifestAndRacingWriterIsNotOverwritten() async throws {
    let git: BackupGit = BackupGit()
    let client: BackupRemote = try remote(git)
    let file: URL = try source()
    await git.set(.changed)
    do {
      _ = try await client.upload(file: file)
      XCTFail("Privacy change ignored")
    } catch BackupRemoteError.unsafeRepository {}
    let count: Int = await git.writes
    XCTAssertEqual(count, 1)
    await git.set(.ready)
    _ = try await client.upload(file: file)
    await git.set(.conflict)
    do {
      _ = try await client.upload(file: file)
      XCTFail("A rejected reference update is not success")
    } catch BackupRemoteError.conflict {}
  }

  func testDamageAndCancellationDoNotPublishPartialFiles() async throws {
    let git: BackupGit = BackupGit()
    let client: BackupRemote = try remote(git)
    _ = try await client.upload(file: source())
    let list: [BackupRemoteSnapshot] = try await client.snapshots()
    let snapshot: BackupRemoteSnapshot = try XCTUnwrap(list.first)
    let destination: URL = try source(Data([99]))
    for mode: BackupGit.Mode in [.damaged, .cancelled] {
      await git.set(mode)
      do {
        try await client.download(snapshot, to: destination)
        XCTFail("Unexpected restore")
      } catch is CancellationError {
        XCTAssertEqual(mode, .cancelled)
      } catch BackupRemoteError.invalidData {
        XCTAssertEqual(mode, .damaged)
      }
      XCTAssertEqual(try Data(contentsOf: destination), Data([99]))
      let directory: URL = destination.deletingLastPathComponent()
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["encrypted"])
    }
  }
}
