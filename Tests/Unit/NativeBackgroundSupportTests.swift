import AVFoundation
import CoreLocation
import XCTest
@testable import Magpie

private final class LocationProbe: CLLocationManager {
  var active: Bool = false
  var state: CLAuthorizationStatus = .notDetermined
  var whenInUsePrompts: Int = 0
  var alwaysPrompts: Int = 0
  var updates: Bool = false
  override var authorizationStatus: CLAuthorizationStatus { state }
  override func requestWhenInUseAuthorization() { whenInUsePrompts += 1 }
  override func requestAlwaysAuthorization() { alwaysPrompts += 1 }
  override func startUpdatingLocation() { updates = true }
  override func stopUpdatingLocation() { updates = false }
}

final class NativeBackgroundSupportTests: XCTestCase {
  @MainActor
  func testLegacyKeepaliveOptOutMigratesOnAndExplicitOptOutPersists() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set(false, forKey: "magpie.background.audio")
    prefs.set(false, forKey: "magpie.background.location")
    prefs.set(false, forKey: "backgroundGraceEnabled")
    prefs.set(false, forKey: "magpie.background.gateway")
    prefs.set(false, forKey: "keepScreenAwakeForLocalService")
    prefs.set(true, forKey: "magpie.background.defaultsMigrated")

    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs)
    XCTAssertTrue(support.audio)
    XCTAssertTrue(support.location)
    XCTAssertTrue(prefs.bool(forKey: "backgroundGraceEnabled"))
    XCTAssertTrue(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.gateway"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.defaultsMigrated"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))

    prefs.set(false, forKey: "keepScreenAwakeForLocalService")
    NativeBackgroundSupport.migrateDefaults(prefs)
    XCTAssertFalse(prefs.bool(forKey: "keepScreenAwakeForLocalService"))

    support.setAudio(false)
    support.setLocation(false)
    support.setAudio(true)
    support.setLocation(true)
    XCTAssertFalse(support.audio)
    XCTAssertFalse(support.location)
    support.setEnabled(true)
    XCTAssertTrue(support.audioStatus.isEmpty)
    XCTAssertTrue(support.locationStatus.isEmpty)
    support.setEnabled(false)
    XCTAssertFalse(support.hasRunningResources)

    let restored: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs)
    XCTAssertFalse(restored.audio)
    XCTAssertFalse(restored.location)
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.audio"))
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.location"))
  }

  @MainActor
  func testKeepScreenAwakeDefaultsOnForNewInstall() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }

    NativeBackgroundSupport.migrateDefaults(prefs)
    XCTAssertTrue(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.gateway"))
    XCTAssertTrue(prefs.bool(forKey: "backgroundGraceEnabled"))
  }

  @MainActor
  func testServiceStartAutomaticallyStartsAudioAndRequestsAlwaysLocation() async throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let probe: LocationProbe = LocationProbe()
    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs, isApplicationActive: { probe.active }, makeLocationManager: { probe })
    defer { support.setEnabled(false) }

    support.setEnabled(true)
    XCTAssertEqual(probe.whenInUsePrompts, 0)
    XCTAssertFalse(probe.updates)
    probe.active = true
    support.setEnabled(true)
    XCTAssertTrue(support.audio)
    XCTAssertTrue(support.location)
    XCTAssertFalse(support.audioStatus.isEmpty)
    XCTAssertEqual(probe.whenInUsePrompts, 1)

    probe.state = .authorizedWhenInUse
    support.locationManagerDidChangeAuthorization(probe)
    for _ in 0..<50 where !probe.updates {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(probe.alwaysPrompts, 1)
    XCTAssertTrue(probe.updates)
    XCTAssertTrue(probe.allowsBackgroundLocationUpdates)
    XCTAssertEqual(probe.desiredAccuracy, kCLLocationAccuracyThreeKilometers)
    XCTAssertTrue(support.locationStatus.contains("始终允许"))

    probe.state = .denied
    support.locationManagerDidChangeAuthorization(probe)
    for _ in 0..<50 where support.location {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertFalse(support.location)
    XCTAssertFalse(probe.updates)
    XCTAssertFalse(probe.allowsBackgroundLocationUpdates)
    XCTAssertNil(probe.delegate)

    support.setEnabled(false)
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertTrue(support.locationStatus.isEmpty)
    XCTAssertTrue(support.audioStatus.isEmpty)
    XCTAssertEqual(probe.alwaysPrompts, 1)
  }

  func testSilentTrackCanBeDecoded() throws {
    let data: Data = NativeBackgroundSupport.silentTrack()
    XCTAssertEqual(data.count, 32044)
    XCTAssertTrue(data.dropFirst(44).allSatisfy { $0 == 0 })
    let player: AVAudioPlayer = try AVAudioPlayer(data: data)
    XCTAssertEqual(player.duration, 2, accuracy: 0.001)
    XCTAssertEqual(player.numberOfChannels, 1)
  }

  func testBackgroundModesAndReducedLocationPurpose() throws {
    let info: [String: Any] = try XCTUnwrap(Bundle.main.infoDictionary)
    let modes: [String] = try XCTUnwrap(info["UIBackgroundModes"] as? [String])
    XCTAssertEqual(Set(modes), Set(["processing", "audio", "location"]))
    XCTAssertEqual(info["NSLocationDefaultAccuracyReduced"] as? Bool, true)
    XCTAssertTrue((info["NSLocationWhenInUseUsageDescription"] as? String)?.contains("定位") == true)
    XCTAssertTrue((info["NSLocationAlwaysAndWhenInUseUsageDescription"] as? String)?.contains("定位") == true)
  }
}
