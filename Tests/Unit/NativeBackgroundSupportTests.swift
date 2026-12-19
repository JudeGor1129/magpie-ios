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
  func testOptOutAndPowerSavingMigrationStayOff() throws {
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
    XCTAssertFalse(support.audio)
    XCTAssertFalse(support.location)
    XCTAssertFalse(prefs.bool(forKey: "backgroundGraceEnabled"))
    XCTAssertFalse(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.gateway"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))

    support.setEnabled(true)
    support.resumeIfNeeded()
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertTrue(support.audioStatus.isEmpty)
    XCTAssertTrue(support.locationStatus.isEmpty)
    support.setEnabled(false)

    let restored: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs)
    XCTAssertFalse(restored.audio)
    XCTAssertFalse(restored.location)
  }

  @MainActor
  func testPowerIntensiveOptionsDefaultOffForNewInstall() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }

    NativeBackgroundSupport.migrateDefaults(prefs)
    XCTAssertFalse(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.gateway"))
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.audio"))
    XCTAssertFalse(prefs.bool(forKey: "magpie.background.location"))
    XCTAssertTrue(prefs.bool(forKey: "backgroundGraceEnabled"))
  }

  @MainActor
  func testLegacyOptionsRequireExplicitConsentAndFollowServiceLifetime() async throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set(true, forKey: "magpie.background.audio")
    prefs.set(true, forKey: "magpie.background.location")
    let probe: LocationProbe = LocationProbe()
    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs, isApplicationActive: { probe.active }, makeLocationManager: { probe })
    defer { support.setEnabled(false) }

    probe.active = true
    support.setEnabled(true)
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertEqual(probe.whenInUsePrompts, 0)
    XCTAssertFalse(support.audio)
    XCTAssertFalse(support.location)
    support.setLocation(true)
    XCTAssertTrue(support.hasRunningResources)
    XCTAssertEqual(probe.whenInUsePrompts, 1)
    XCTAssertFalse(probe.updates)

    probe.state = .authorizedAlways
    support.locationManagerDidChangeAuthorization(probe)
    for _ in 0..<50 where !probe.updates {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertTrue(probe.updates)
    XCTAssertTrue(probe.allowsBackgroundLocationUpdates)
    XCTAssertEqual(probe.desiredAccuracy, kCLLocationAccuracyThreeKilometers)

    support.setEnabled(true)
    support.resumeIfNeeded()
    XCTAssertTrue(probe.updates)
    XCTAssertEqual(probe.whenInUsePrompts, 1)
    support.setEnabled(false)
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertFalse(probe.updates)
    XCTAssertFalse(probe.allowsBackgroundLocationUpdates)
    let restored: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs)
    XCTAssertTrue(restored.location)
    XCTAssertFalse(restored.hasRunningResources)
  }

  @MainActor
  func testIdleServiceNeverStartsAudioOrLocationByDefault() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let probe: LocationProbe = LocationProbe()
    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs, isApplicationActive: { true }, makeLocationManager: { probe })
    let continuation: NativeGatewayContinuation = NativeGatewayContinuation(defaults: prefs)
    for foreground: Bool in [true, false, true, false] {
      support.setEnabled(true)
      if foreground { support.resumeIfNeeded() }
      continuation.configure(enabled: true, foreground: foreground)
      XCTAssertNil(continuation.batch)
      XCTAssertFalse(continuation.accepted)
      XCTAssertFalse(continuation.canRequestContinuation)
      XCTAssertFalse(support.hasRunningResources)
    }
    XCTAssertEqual(probe.whenInUsePrompts + probe.alwaysPrompts, 0)
    XCTAssertFalse(probe.updates)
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
