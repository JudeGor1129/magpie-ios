import CryptoKit
import Foundation
import SQLite3

enum SnapshotFailure: LocalizedError {
  case invalid, changed, unsupported, limit, locked, pending, noData, save

  var errorDescription: String? {
    switch self {
    case .invalid: return "恢复密钥不匹配，或备份不完整。"
    case .changed: return "备份时文件发生变化。请等当前操作结束后再试。"
    case .unsupported: return "数据目录包含链接或不支持的文件，已停止备份。"
    case .limit: return "超出单份备份上限（2 GiB、10 万个文件和目录）。"
    case .locked: return "无法访问钥匙串，请解锁设备后重试。"
    case .pending: return "已有待恢复的数据，请先重新启动或取消恢复。"
    case .noData: return "本机核心尚未创建配置，未上传空备份。"
    case .save: return "无法安全保存数据，请检查可用空间或稍后重试。"
    }
  }
}

enum SnapshotArchive {
  typealias Failure = SnapshotFailure
  static let block: Int = 1024 * 1024
  static let limit: Int = 2 * 1024 * 1024 * 1024
  static let magic: Data = Data("MAGPIE-VAULT-1\n".utf8)
  static let excluded: Set<String> = ["tmp", "logs", "cache"]
  static let settings: Set<String> = ["magpie.updates.automatic", "backgroundGraceEnabled", "keepScreenAwakeForLocalService", "magpie.background.audio", "magpie.background.location", "magpie.background.gateway", "magpie.background.manualOnly.v207", "magpie.background.serviceOptions.v208", "magpie.background.defaultsMigrated", "magpie.background.lockScreenAutoEnabledMigrated"]

  static func preferences(_ store: UserDefaults = .standard) -> [String: Bool] {
    var result: [String: Bool] = [:]
    for key: String in settings { result[key] = store.object(forKey: key) as? Bool }
    return result
  }

  static func hasData(_ root: URL) -> Bool {
    let paths: [String] = ["config/magpie", "remote-connections.plist"]
    return paths.contains { path in
      let item: URL = root.appendingPathComponent(path)
      if path.hasSuffix(".plist") { return FileManager.default.fileExists(atPath: item.path) }
      return (try? FileManager.default.contentsOfDirectory(atPath: item.path).isEmpty) == false
    }
  }

  static func valid(_ name: String) -> Bool {
    let parts: [String] = name.components(separatedBy: "/")
    return !["state/magpie/app.log", "state/magpie/app.old.log"].contains(name) && !excluded.contains(parts[0]) && parts.count <= 128 && name.utf8.count <= 4096 && !name.contains("\0") && !name.contains("\\") && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
  }

  private struct Entry: Codable {
    let path: String
    let size: Int
  }

  private final class Frames {
    let file: FileHandle
    let key: SymmetricKey
    var index: UInt64 = 0
    init(file: FileHandle, recovery: Data, writing: Bool) throws {
      self.file = file
      guard recovery.count == 32 else { throw Failure.invalid }
      let salt: Data
      if writing {
        salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try file.write(contentsOf: magic + salt)
      } else {
        guard try file.read(upToCount: magic.count) == magic, let raw: Data = try file.read(upToCount: 32), raw.count == 32 else { throw Failure.invalid }
        salt = raw
      }
      key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: recovery), salt: salt, info: magic, outputByteCount: 32)
    }

    private func context(_ type: UInt8) -> Data {
      defer { index += 1 }
      return Data([type]) + withUnsafeBytes(of: index.bigEndian) { Data($0) }
    }

    func put(_ plain: Data, type: UInt8) throws {
      try Task.checkCancellation()
      guard plain.count <= block, let data: Data = try AES.GCM.seal(plain, using: key, authenticating: context(type)).combined,
            try file.offset() + UInt64(data.count + 4) <= UInt64(limit) else { throw Failure.limit }
      try file.write(contentsOf: withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) })
      try file.write(contentsOf: data)
    }

    func get(_ type: UInt8) throws -> Data {
      try Task.checkCancellation()
      guard let prefix: Data = try file.read(upToCount: 4), prefix.count == 4 else { throw Failure.invalid }
      let size: Int = prefix.reduce(0) { ($0 << 8) | Int($1) }
      guard (28...(block + 28)).contains(size), let bytes: Data = try file.read(upToCount: size), bytes.count == size else { throw Failure.invalid }
      do { return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: context(type)) }
      catch { throw Failure.invalid }
    }
  }

  private static func database(_ source: URL, to destination: URL) throws {
    var input: OpaquePointer?
    var output: OpaquePointer?
    defer { sqlite3_close(input); sqlite3_close(output) }
    guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
          let job: OpaquePointer = sqlite3_backup_init(output, "main", input, "main") else { throw Failure.changed }
    defer { sqlite3_backup_finish(job) }
    let deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(120))
    while true {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw Failure.changed }
      let code: Int32 = sqlite3_backup_step(job, 256)
      if code == SQLITE_DONE { break }
      guard code == SQLITE_OK else { throw Failure.changed }
    }
  }

  private static func sqlite(_ url: URL) throws -> Bool {
    let file: FileHandle = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try file.read(upToCount: 16) == Data("SQLite format 3\0".utf8)
  }

  private static func stamp(_ url: URL) throws -> [String] {
    let attributes: [FileAttributeKey: Any] = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
          let date: Date = attributes[.modificationDate] as? Date else { throw Failure.unsupported }
    return [String(date.timeIntervalSinceReferenceDate), String(describing: attributes[.size]), String(describing: attributes[.systemFileNumber])]
  }

  static func create(root: URL, to destination: URL, recovery: Data, preferences: [String: Bool]) throws {
    let fm: FileManager = .default
    guard try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else { throw Failure.unsupported }
    guard hasData(root) else { throw Failure.noData }
    try Data().write(to: destination, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
    var done: Bool = false
    defer { if !done { try? fm.removeItem(at: destination) } }
    let output: FileHandle = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    let writer: Frames = try Frames(file: output, recovery: recovery, writing: true)
    let encoder: JSONEncoder = JSONEncoder()
    try writer.put(encoder.encode(preferences), type: 0)
    var count: Int = 0
    var revisions: [URL: [String]] = [:]
    func visit(_ directory: URL, _ parent: String) throws {
      let children: [String] = try fm.contentsOfDirectory(atPath: directory.path).sorted()
      var sidecars: Set<String> = []
      for name: String in children {
        try Task.checkCancellation()
        if (parent.isEmpty && excluded.contains(name)) || sidecars.contains(name) { continue }
        let path: String = parent.isEmpty ? name : parent + "/" + name
        if path == "state/magpie/app.log" || path == "state/magpie/app.old.log" { continue }
        guard valid(path) else { throw Failure.unsupported }
        let item: URL = directory.appendingPathComponent(name)
        let type: FileAttributeType? = try fm.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
        count += 1
        guard count <= 100000 else { throw Failure.limit }
        if type == .typeDirectory {
          try writer.put(encoder.encode(Entry(path: path, size: -1)), type: 1)
          try visit(item, path)
          continue
        }
        let original: [String] = try stamp(item)
        let isDatabase: Bool = try sqlite(item)
        let temp: URL = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { if isDatabase { try? fm.removeItem(at: temp) } }
        if isDatabase {
          try database(item, to: temp)
          for suffix: String in ["-wal", "-shm", "-journal"] { sidecars.insert(name + suffix) }
        } else { revisions[item] = original }
        let input: FileHandle = try FileHandle(forReadingFrom: isDatabase ? temp : item)
        defer { try? input.close() }
        let length: UInt64 = try input.seekToEnd()
        guard length <= UInt64(limit) else { throw Failure.limit }
        try input.seek(toOffset: 0)
        var remaining: Int = Int(length)
        try writer.put(encoder.encode(Entry(path: path, size: remaining)), type: 1)
        while remaining > 0 {
          let n: Int = min(remaining, block)
          guard let bytes: Data = try input.read(upToCount: n), bytes.count == n else { throw Failure.changed }
          try writer.put(bytes, type: 2)
          remaining -= n
        }
      }
    }
    try visit(root, "")
    for (item, original) in revisions {
      try Task.checkCancellation()
      guard try stamp(item) == original else { throw Failure.changed }
    }
    try writer.put(Data(), type: 1)
    try output.synchronize()
    done = true
  }

  static func extract(_ file: URL, to root: URL, recovery: Data) throws -> [String: Bool] {
    let fm: FileManager = .default
    let input: FileHandle = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    let length: UInt64 = try input.seekToEnd()
    guard length <= UInt64(limit) else { throw Failure.limit }
    try input.seek(toOffset: 0)
    let reader: Frames = try Frames(file: input, recovery: recovery, writing: false)
    let decoder: JSONDecoder = JSONDecoder()
    let prefs: [String: Bool] = try decoder.decode([String: Bool].self, from: reader.get(0))
    guard Set(prefs.keys).isSubset(of: settings) else { throw Failure.invalid }
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var done: Bool = false
    defer { if !done { try? fm.removeItem(at: root) } }
    var count: Int = 0
    while true {
      let raw: Data = try reader.get(1)
      if raw.isEmpty { break }
      let row: Entry = try decoder.decode(Entry.self, from: raw)
      count += 1
      guard count <= 100000, valid(row.path), (-1...limit).contains(row.size) else { throw Failure.invalid }
      let url: URL = root.appendingPathComponent(row.path)
      if row.size < 0 {
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        continue
      }
      try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      let output: FileHandle = try FileHandle(forWritingTo: url)
      defer { try? output.close() }
      var remaining: Int = row.size
      while remaining > 0 {
        let data: Data = try reader.get(2)
        guard data.count == min(remaining, block) else { throw Failure.invalid }
        try output.write(contentsOf: data)
        remaining -= data.count
      }
      try output.close()
    }
    guard try input.offset() == length, count > 0 else { throw Failure.invalid }
    done = true
    return prefs
  }
}
