import Foundation
import SQLite3
import XCTest
@testable import Magpie

final class SnapshotArchiveTests: XCTestCase {
  private let key: Data = Data(repeating: 42, count: 32)
  private let fm: FileManager = .default
  private let prefs: [String: Bool] = ["keepScreenAwakeForLocalService": true]
  private let providers: String = "config/magpie/providers.json"

  private func fixture() throws -> SnapshotStore {
    let url: URL = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: SnapshotStore = SnapshotStore(support: url)
    try fm.createDirectory(at: store.root.appendingPathComponent("config/magpie"), withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    try Data("{\"providers\":[]}".utf8).write(to: store.root.appendingPathComponent(providers))
    return store
  }

  private func seal(_ store: SnapshotStore) throws -> URL {
    let sealed: URL = store.support.appendingPathComponent(UUID().uuidString)
    try SnapshotArchive.create(root: store.root, to: sealed, recovery: key, preferences: prefs)
    return sealed
  }

  func testEncryptedRoundTripAndExclusions() throws {
    let store: SnapshotStore = try fixture()
    let content: Data = Data(repeating: 29, count: SnapshotArchive.block + 17)
    let file: String = "config/magpie/插件.data"
    try content.write(to: store.root.appendingPathComponent(file))
    for name: String in ["cache", "logs", "tmp", "state/magpie"] {
      let folder: URL = store.root.appendingPathComponent(name)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data([9]).write(to: folder.appendingPathComponent("app.log"))
    }
    let first: URL = try seal(store)
    let ciphertext: Data = try Data(contentsOf: first)
    XCTAssertNotEqual(ciphertext, try Data(contentsOf: seal(store)))
    XCTAssertNil(ciphertext.range(of: Data(providers.utf8)))
    let result: URL = store.support.appendingPathComponent("Test")
    XCTAssertEqual(try SnapshotArchive.extract(first, to: result, recovery: key), prefs)
    XCTAssertEqual(try Data(contentsOf: result.appendingPathComponent(file)), content)
    for name: String in ["cache", "logs", "tmp", "state/magpie/app.log"] {
      XCTAssertFalse(store.exists(result.appendingPathComponent(name)))
    }
  }

  func testWrongKeyDamageAndTruncationLeaveNoFiles() throws {
    let store: SnapshotStore = try fixture()
    let source: URL = try seal(store)
    let result: URL = store.support.appendingPathComponent("Test")
    let original: Data = try Data(contentsOf: source)
    XCTAssertThrowsError(try SnapshotArchive.extract(source, to: result, recovery: Data(repeating: 8, count: 32)))
    var altered: Data = original
    altered[altered.count - 1] ^= 1
    for bytes: Data in [altered, Data(original.dropLast()), original + Data([0])] {
      try bytes.write(to: source)
      XCTAssertThrowsError(try SnapshotArchive.extract(source, to: result, recovery: key))
      XCTAssertFalse(store.exists(result))
      XCTAssertTrue(store.exists(store.root.appendingPathComponent(providers)))
    }
  }

  func testPathsAndSymbolicLinks() throws {
    for path: String in ["", "..", "a/../b", "/tmp/a", "ab//cd", "a/./b", "c\\d", "tmp/log", "logs/error", "cache/items"] {
      XCTAssertFalse(SnapshotArchive.valid(path))
    }
    let store: SnapshotStore = try fixture()
    try fm.createSymbolicLink(at: store.root.appendingPathComponent("redirect"), withDestinationURL: store.support)
    XCTAssertThrowsError(try seal(store))
  }

  func testDatabaseIncludesUncheckpointedWrites() throws {
    let store: SnapshotStore = try fixture()
    let db: String = "config/magpie/report.db"
    var source: OpaquePointer?
    var restored: OpaquePointer?
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement); sqlite3_close(restored); sqlite3_close(source) }
    XCTAssertEqual(sqlite3_open(store.root.appendingPathComponent(db).path, &source), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(source, "PRAGMA journal_mode=WAL; CREATE TABLE events(n integer); INSERT INTO events VALUES(51);", nil, nil, nil), SQLITE_OK)
    let url: URL = try seal(store)
    let result: URL = store.support.appendingPathComponent("Test")
    _ = try SnapshotArchive.extract(url, to: result, recovery: key)
    XCTAssertFalse(store.exists(result.appendingPathComponent(db + "-wal")))
    XCTAssertEqual(sqlite3_open(result.appendingPathComponent(db).path, &restored), SQLITE_OK)
    XCTAssertEqual(sqlite3_prepare_v2(restored, "SELECT n FROM events", -1, &statement, nil), SQLITE_OK)
    XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
    XCTAssertEqual(sqlite3_column_int(statement, 0), 51)
  }

  func testStagedRestoreAndCancelledRollbackRetainPrevious() throws {
    let store: SnapshotStore = try fixture()
    let suite: String = "test.snapshot." + UUID().uuidString
    let defaults: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let source: URL = try seal(store)
    let file: URL = store.root.appendingPathComponent(providers)
    let original: Data = try Data(contentsOf: file)
    let updated: Data = Data("{\"changed\":true}".utf8)
    try updated.write(to: file)
    try store.stage(source, recovery: key)
    XCTAssertEqual(try Data(contentsOf: file), updated)
    XCTAssertThrowsError(try store.stage(source, recovery: key))
    try store.cancel()
    XCTAssertEqual(try Data(contentsOf: file), updated)
    try store.stage(source, recovery: key)
    try store.install(defaults: defaults)
    XCTAssertTrue(defaults.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertEqual(try Data(contentsOf: file), original)
    try store.queuePrevious()
    try store.cancel()
    XCTAssertTrue(store.exists(store.previous))
    try store.queuePrevious()
    try store.install(defaults: defaults)
    XCTAssertEqual(try Data(contentsOf: file), updated)
    XCTAssertFalse(defaults.bool(forKey: "keepScreenAwakeForLocalService"))
  }

  func testInterruptedDirectoryMoveResumesBeforeCoreStart() throws {
    let store: SnapshotStore = try fixture()
    let suite: String = "test.snapshot." + UUID().uuidString
    let defaults: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let source: URL = try seal(store)
    try store.stage(source, recovery: key)
    let old: URL = store.pending.appendingPathComponent("Before")
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: old.appendingPathComponent("Preferences.json"))
    try fm.moveItem(at: store.root, to: old.appendingPathComponent("Files"))
    XCTAssertFalse(store.canCancel)
    try store.install(defaults: defaults)
    XCTAssertTrue(store.exists(store.root.appendingPathComponent(providers)))
    XCTAssertTrue(store.exists(store.previous.appendingPathComponent("Files/" + providers)))
    XCTAssertFalse(store.exists(store.pending))
  }

  func testScheduleUsesLocalClockAndIntervalBounds() throws {
    var calendar: Calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let start: Date = Date(timeIntervalSince1970: 0)
    var plan: SnapshotSchedule = SnapshotSchedule()
    XCTAssertNil(plan.next(after: start))
    plan.mode = .daily
    plan.hour = 3
    plan.minute = 15
    let daily: Date = try XCTUnwrap(plan.next(after: start, calendar: calendar))
    XCTAssertEqual(daily.timeIntervalSince1970, 11700)
    XCTAssertEqual(plan.next(after: daily, calendar: calendar), daily.addingTimeInterval(86400))
    plan.mode = .interval
    for (hours, expected) in [(0,1), (6,6), (168,168), (300,168)] {
      plan.interval = hours
      XCTAssertEqual(plan.next(after: start), start.addingTimeInterval(Double(expected * 3600)))
    }
  }
}
