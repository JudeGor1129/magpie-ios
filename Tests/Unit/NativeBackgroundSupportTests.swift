import AVFoundation
import XCTest
@testable import Magpie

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
