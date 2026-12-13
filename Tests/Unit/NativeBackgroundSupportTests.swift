import AVFoundation
import CoreLocation
import XCTest
@testable import Magpie

private final class LocationProbe: CLLocationManager {
  var state: CLAuthorizationStatus = .notDetermined
  var prompts: Int = 0
  var updates: Bool = false
  override var authorizationStatus: CLAuthorizationStatus { state }
  override func requestWhenInUseAuthorization() { prompts += 1 }
  override func startUpdatingLocation() { updates = true }
  override func stopUpdatingLocation() { updates = false }
}

final class NativeBackgroundSupportTests: XCTestCase {
  @MainActor
  func testBackgroundModesRequireOptInAndAnActiveCore() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs)
    XCTAssertFalse(support.audio)
    XCTAssertFalse(support.location)
    support.setAudio(true)
    support.setLocation(true)
    XCTAssertFalse(support.audio)
    XCTAssertFalse(support.location)
    support.setEnabled(true)
    XCTAssertTrue(support.locationStatus.isEmpty)
    XCTAssertTrue(support.audioStatus.isEmpty)
    support.setEnabled(false)
    XCTAssertNil(prefs.object(forKey: "magpie.background.location"))
    XCTAssertNil(prefs.object(forKey: "magpie.background.audio"))
  }

  @MainActor
  func testBackgroundShutdownAndPermissionChanges() async throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let probe: LocationProbe = LocationProbe()
    let support: NativeBackgroundSupport = NativeBackgroundSupport(defaults: prefs, makeLocationManager: { probe })
    defer { support.setEnabled(false) }
    support.setEnabled(true)
    XCTAssertEqual(probe.prompts, 0)
    support.setLocation(true)
    XCTAssertEqual(probe.prompts, 1)
    probe.state = .denied
    support.setEnabled(true)
    XCTAssertFalse(support.location)
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertNil(probe.delegate)
    probe.state = .authorizedWhenInUse
    support.setLocation(true)
    XCTAssertTrue(probe.updates)
    XCTAssertTrue(probe.allowsBackgroundLocationUpdates)
    XCTAssertEqual(probe.desiredAccuracy, kCLLocationAccuracyThreeKilometers)
    support.setAudio(true)
    XCTAssertTrue(support.audio)
    XCTAssertFalse(support.audioStatus.isEmpty)
    support.setEnabled(false)
    support.locationManagerDidChangeAuthorization(probe)
    await Task.yield()
    XCTAssertFalse(probe.updates)
    XCTAssertFalse(probe.allowsBackgroundLocationUpdates)
    XCTAssertNil(probe.delegate)
    XCTAssertFalse(support.hasRunningResources)
    XCTAssertTrue(support.locationStatus.isEmpty)
    XCTAssertTrue(support.audioStatus.isEmpty)
    XCTAssertEqual(probe.prompts, 1)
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
    XCTAssertNil(info["NSLocationAlwaysAndWhenInUseUsageDescription"])
  }
}
