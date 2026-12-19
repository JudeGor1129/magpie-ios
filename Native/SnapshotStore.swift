import Foundation
import Security

struct SnapshotProfile: Codable, Sendable {
  let repository: String
  let token: String
  let key: Data

  var remote: BackupRemote {
    get throws { try BackupRemote(token: token, repository: repository) }
  }

  private static var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ai.usemagpie.backup.v1", kSecAttrAccount as String: "active"]
  }

  static func read() throws -> Self? {
    var request: [String: Any] = query
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var value: CFTypeRef?
    let status: OSStatus = SecItemCopyMatching(request as CFDictionary, &value)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data: Data = value as? Data else { throw SnapshotFailure.locked }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  func save() throws {
    _ = try remote
    guard key.count == 32 else { throw SnapshotFailure.invalid }
    let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    var result: OSStatus = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
    if result == errSecItemNotFound {
      result = SecItemAdd(Self.query.merging(values) { _, next in next } as CFDictionary, nil)
    }
    guard result == errSecSuccess else { throw SnapshotFailure.locked }
  }

  static func clear() throws {
    let result: OSStatus = SecItemDelete(query as CFDictionary)
    guard result == errSecSuccess || result == errSecItemNotFound else { throw SnapshotFailure.locked }
  }
}

struct SnapshotStore: Sendable {
  let support: URL
  static let live: Self = Self(support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
  private var fm: FileManager { .default }
  var root: URL { support.appendingPathComponent("Magpie", isDirectory: true) }
  var vault: URL { support.appendingPathComponent("MagpieVault", isDirectory: true) }
  var pending: URL { vault.appendingPathComponent("Pending") }
  var previous: URL { vault.appendingPathComponent("Previous") }
  private var committed: URL { vault.appendingPathComponent("Replaced") }
  private var work: URL { vault.appendingPathComponent("Work") }
  func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
  private func data(_ slot: URL) -> URL { slot.appendingPathComponent("Files") }
  private func preferences(_ slot: URL) -> URL { slot.appendingPathComponent("Preferences.json") }

  private func create(_ directory: URL) throws {
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o700])
  }

  private func prepare() throws {
    guard !exists(pending) else { throw SnapshotFailure.pending }
    var directory: URL = vault
    try create(directory)
    var values: URLResourceValues = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    if exists(work) { try fm.removeItem(at: work) }
    try create(work)
  }

  func backup(using profile: SnapshotProfile) async throws -> String {
    try prepare()
    defer { try? fm.removeItem(at: work) }
    let file: URL = work.appendingPathComponent("sealed")
    try SnapshotArchive.create(root: root, to: file, recovery: profile.key, preferences: SnapshotArchive.preferences())
    return try await profile.remote.upload(file: file)
  }

  func restore(_ entry: BackupRemoteSnapshot, using profile: SnapshotProfile) async throws {
    try prepare()
    defer { try? fm.removeItem(at: work) }
    let file: URL = work.appendingPathComponent("sealed")
    try await profile.remote.download(entry, to: file)
    try stage(file, recovery: profile.key)
  }

  func stage(_ file: URL, recovery: Data) throws {
    guard !exists(pending) else { throw SnapshotFailure.pending }
    let next: URL = work.appendingPathComponent("Next")
    try create(next)
    let restored: URL = data(next)
    let prefs: [String: Bool] = try SnapshotArchive.extract(file, to: restored, recovery: recovery)
    guard SnapshotArchive.hasData(restored) else { throw SnapshotFailure.invalid }
    let remoteFile: URL = restored.appendingPathComponent("remote-connections.plist")
    if exists(remoteFile) {
      let list: [NativeConnection] = try PropertyListDecoder().decode([NativeConnection].self, from: Data(contentsOf: remoteFile))
      let fresh: [NativeConnection] = try list.map { record in
        let url: URL = try NativeEndpointPolicy.validatedBaseURL(record.endpoint)
        return NativeConnection(id: UUID(), name: record.name, endpoint: url.absoluteString)
      }
      try NativeConnectionRepository(rootURL: restored).save(fresh)
    }
    try JSONEncoder().encode(prefs).write(to: preferences(next), options: .atomic)
    try Task.checkCancellation()
    try fm.moveItem(at: next, to: pending)
  }

  var canCancel: Bool {
    exists(data(pending)) && !exists(data(pending.appendingPathComponent("Before"))) && exists(root)
  }

  func cancel() throws {
    guard canCancel else { throw SnapshotFailure.pending }
    if exists(pending.appendingPathComponent("Rollback")) {
      try fm.moveItem(at: pending, to: previous)
    } else {
      let cancelled: URL = vault.appendingPathComponent("Cancelled")
      if exists(cancelled) { try fm.removeItem(at: cancelled) }
      try fm.moveItem(at: pending, to: cancelled)
      try? fm.removeItem(at: cancelled)
    }
  }

  func queuePrevious() throws {
    guard !exists(pending), exists(data(previous)) else { throw SnapshotFailure.pending }
    try Data().write(to: previous.appendingPathComponent("Rollback"), options: .atomic)
    try fm.moveItem(at: previous, to: pending)
  }

  func install(defaults: UserDefaults = .standard) throws {
    let applied: URL = vault.appendingPathComponent("Applied")
    for stale: URL in [work, applied, vault.appendingPathComponent("Cancelled")] where exists(stale) {
      try? fm.removeItem(at: stale)
    }
    guard exists(pending) else { return }
    let before: URL = pending.appendingPathComponent("Before")
    let oldRoot: URL = data(before)
    let next: URL = data(pending)
    let prefs: [String: Bool] = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: preferences(pending)))
    guard Set(prefs.keys).isSubset(of: SnapshotArchive.settings) else { throw SnapshotFailure.invalid }
    if exists(next) {
      try create(before)
      if !exists(oldRoot) {
        try JSONEncoder().encode(SnapshotArchive.preferences(defaults)).write(to: preferences(before), options: .atomic)
        if !exists(root) { try create(root) }
        try fm.moveItem(at: root, to: oldRoot)
      }
      do { try fm.moveItem(at: next, to: root) }
      catch {
        if !exists(root) { try fm.moveItem(at: oldRoot, to: root) }
        throw SnapshotFailure.save
      }
    }
    guard exists(root), exists(oldRoot) || exists(data(previous)) else { throw SnapshotFailure.invalid }
    for name: String in SnapshotArchive.settings { defaults.set(prefs[name], forKey: name) }
    if exists(before) {
      if exists(previous) {
        if exists(committed) { try fm.removeItem(at: committed) }
        try fm.moveItem(at: previous, to: committed)
      }
      try fm.moveItem(at: before, to: previous)
    }
    try fm.moveItem(at: pending, to: applied)
    try? fm.removeItem(at: applied)
    try? fm.removeItem(at: committed)
    defaults.removeObject(forKey: "magpie.updates.lastSuccess")
    defaults.removeObject(forKey: "magpie.updates.lastAttempt")
    defaults.set("已完成本机数据恢复。请检查服务商登录状态和远程密钥。", forKey: "magpie.vault.result")
  }
}
