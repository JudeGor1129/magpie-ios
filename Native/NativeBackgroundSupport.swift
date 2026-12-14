import AVFoundation
import CoreLocation
import SwiftUI
import UIKit

@MainActor
final class NativeBackgroundSupport: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published private(set) var audio: Bool = false
  @Published private(set) var location: Bool = false
  @Published private(set) var audioStatus: String = ""
  @Published private(set) var locationStatus: String = ""
  private var player: AVAudioPlayer?
  private var manager: CLLocationManager?
  private var enabled: Bool = false
  private var workActive: Bool = false
  private var interrupted: Bool = false
  private var sessionActive: Bool = false
  private var tracking: Bool = false
  private var requestedAlwaysAuthorization: Bool = false
  private let defaults: UserDefaults
  private let isApplicationActive: @MainActor () -> Bool
  private let makeLocationManager: () -> CLLocationManager
  var hasRunningResources: Bool { player != nil || sessionActive || manager != nil || tracking }

  static func migrateDefaults(_ defaults: UserDefaults) {
    if !defaults.bool(forKey: "magpie.background.manualOnly.v207") {
      defaults.set(false, forKey: "magpie.background.gateway")
      defaults.set(true, forKey: "magpie.background.manualOnly.v207")
    }
    let migrationKey: String = "magpie.background.defaultsMigrated"
    if !defaults.bool(forKey: migrationKey) {
      for key in ["magpie.background.audio", "magpie.background.location"] where defaults.object(forKey: key) == nil {
        defaults.set(false, forKey: key)
      }
      if defaults.object(forKey: "backgroundGraceEnabled") == nil { defaults.set(true, forKey: "backgroundGraceEnabled") }
      defaults.set(true, forKey: migrationKey)
    }
    let lockScreenMigrationKey: String = "magpie.background.lockScreenAutoEnabledMigrated"
    if !defaults.bool(forKey: lockScreenMigrationKey) {
      if defaults.object(forKey: "backgroundGraceEnabled") == nil { defaults.set(true, forKey: "backgroundGraceEnabled") }
      defaults.set(false, forKey: "magpie.background.gateway")
      if defaults.object(forKey: "keepScreenAwakeForLocalService") == nil { defaults.set(false, forKey: "keepScreenAwakeForLocalService") }
      defaults.set(true, forKey: lockScreenMigrationKey)
    }
  }

  init(defaults: UserDefaults = .standard, isApplicationActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }, makeLocationManager: @escaping () -> CLLocationManager = { CLLocationManager() }) {
    self.defaults = defaults
    self.isApplicationActive = isApplicationActive
    self.makeLocationManager = makeLocationManager
    NativeBackgroundSupport.migrateDefaults(defaults)
    super.init()
    audio = defaults.object(forKey: "magpie.background.audio") as? Bool ?? false
    location = defaults.object(forKey: "magpie.background.location") as? Bool ?? false
    defaults.set(audio, forKey: "magpie.background.audio")
    defaults.set(location, forKey: "magpie.background.location")
    NotificationCenter.default.addObserver(self, selector: #selector(interruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(resetMedia), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
  }

  func setEnabled(_ value: Bool) {
    guard enabled != value else { return }
    enabled = value
    if value {
      syncResources()
    } else {
      workActive = false
      releaseAudio()
      stopLocation()
      audioStatus = ""
      locationStatus = ""
    }
  }

  func setWorkActive(_ value: Bool) {
    guard workActive != value else { return }
    workActive = value
    syncResources()
  }

  private func syncResources() {
    guard enabled && workActive else {
      releaseAudio()
      stopLocation()
      if enabled {
        audioStatus = "请求空闲，音频和定位已暂停"
        locationStatus = "请求空闲，定位已暂停"
      }
      return
    }
    syncAudio()
    syncLocation(prompt: true)
  }

  func setAudio(_ value: Bool) {
    guard !value || enabled else { return }
    audio = value
    defaults.set(value, forKey: "magpie.background.audio")
    interrupted = false
    if workActive { syncAudio() } else { releaseAudio(); audioStatus = "请求空闲，音频已暂停" }
  }

  func setLocation(_ value: Bool) {
    guard !value || enabled else { return }
    location = value
    defaults.set(value, forKey: "magpie.background.location")
    if workActive { syncLocation(prompt: value) } else { stopLocation(); locationStatus = "请求空闲，定位已暂停" }
  }

  nonisolated static func silentTrack() -> Data {
    let frames: Int = 16000
    var data: Data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) {
      var little: T = value.littleEndian
      withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
    add(UInt32(36 + frames * 2))
    data.append(Data("WAVEfmt ".utf8))
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(8000))
    add(UInt32(16000))
    add(UInt16(2))
    add(UInt16(16))
    data.append(Data("data".utf8))
    add(UInt32(frames * 2))
    data.append(Data(count: frames * 2))
    return data
  }

  private func syncAudio() {
    guard enabled && workActive, audio else { releaseAudio(); audioStatus = enabled ? "请求空闲，音频已暂停" : ""; return }
    guard !interrupted, player?.isPlaying != true else { return }
    let session: AVAudioSession = .sharedInstance()
    do {
      let next: AVAudioPlayer = try AVAudioPlayer(data: Self.silentTrack())
      next.numberOfLoops = -1
      try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
      try session.setActive(true)
      sessionActive = true
      guard next.play() else { releaseAudio(); audioStatus = "播放未启动，请重新开启"; return }
      player = next
      audioStatus = "正在静音循环播放"
    } catch {
      releaseAudio()
      audioStatus = "音频会话不可用，请稍后重新开启"
    }
  }

  private func releaseAudio() {
    player?.stop()
    player = nil
    if sessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    sessionActive = false
    interrupted = false
  }

  @objc private func interruption(_ event: Notification) {
    guard enabled, audio, let raw = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
    if type == .began {
      interrupted = true
      sessionActive = false
      player?.pause()
      audioStatus = "音频已被系统中断"
    } else if type == .ended {
      let options = AVAudioSession.InterruptionOptions(rawValue: event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
      interrupted = !options.contains(.shouldResume)
      if interrupted { audioStatus = "音频已暂停，可手动重新开启" } else { syncAudio() }
    }
  }

  @objc private func resetMedia() {
    player = nil
    sessionActive = false
    syncAudio()
  }

  private func stopLocation() {
    manager?.stopUpdatingLocation()
    manager?.allowsBackgroundLocationUpdates = false
    manager?.delegate = nil
    manager = nil
    tracking = false
    requestedAlwaysAuthorization = false
  }

  private func syncLocation(prompt: Bool) {
    guard enabled && workActive, location else { stopLocation(); locationStatus = enabled ? "请求空闲，定位已暂停" : ""; return }
    let source: CLLocationManager = manager ?? makeLocationManager()
    if manager == nil {
      manager = source
      source.delegate = self
      source.desiredAccuracy = kCLLocationAccuracyThreeKilometers
      source.distanceFilter = 1000
      source.showsBackgroundLocationIndicator = true
      source.pausesLocationUpdatesAutomatically = false
    }
    switch source.authorizationStatus {
    case .authorizedWhenInUse:
      if !requestedAlwaysAuthorization && isApplicationActive() {
        requestedAlwaysAuthorization = true
        locationStatus = "正在请求始终允许定位，以便锁屏后继续更新"
        source.requestAlwaysAuthorization()
      }
      guard !tracking else {
        locationStatus = "低精度定位已运行；锁屏持续更新需要始终允许"
        return
      }
      guard isApplicationActive() else { locationStatus = "回到前台后启动定位"; return }
      source.allowsBackgroundLocationUpdates = true
      source.startUpdatingLocation()
      tracking = true
      locationStatus = "低精度定位已运行；锁屏持续更新需要始终允许"
    case .authorizedAlways:
      guard !tracking else { locationStatus = "低精度定位已运行"; return }
      guard isApplicationActive() else { locationStatus = "回到前台后启动定位"; return }
      source.allowsBackgroundLocationUpdates = true
      source.startUpdatingLocation()
      tracking = true
      locationStatus = "已启动，等待定位更新"
    case .notDetermined:
      if prompt && isApplicationActive() {
        locationStatus = "等待定位授权"
        source.requestWhenInUseAuthorization()
      } else {
        locationStatus = "回到前台后请求定位授权"
      }
    default:
      stopLocation()
      location = false
      defaults.set(false, forKey: "magpie.background.location")
      locationStatus = "定位不可用，请检查系统定位权限"
    }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let id: ObjectIdentifier = ObjectIdentifier(manager)
    Task { @MainActor [weak self] in
      guard let self, let source = self.manager, ObjectIdentifier(source) == id else { return }
      self.syncLocation(prompt: false)
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    let id: ObjectIdentifier = ObjectIdentifier(manager)
    Task { @MainActor [weak self] in
      guard let self, let source = self.manager, ObjectIdentifier(source) == id, self.tracking else { return }
      self.locationStatus = source.authorizationStatus == .authorizedAlways
        ? "低精度定位已运行"
        : "低精度定位已运行；锁屏持续更新需要始终允许"
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    let id: ObjectIdentifier = ObjectIdentifier(manager)
    let denied: Bool = (error as? CLError)?.code == .denied
    Task { @MainActor [weak self] in
      guard let self, let source = self.manager, ObjectIdentifier(source) == id else { return }
      if denied {
        self.setLocation(false)
        self.locationStatus = "定位已停止，请检查系统权限"
      } else {
        self.locationStatus = "定位信号暂不可用"
      }
    }
  }
}

struct NativeBackgroundOptions: View {
  @ObservedObject var service: NativeBackgroundSupport
  let enabled: Bool

  var body: some View {
    Toggle(isOn: Binding(get: { enabled && service.audio }, set: service.setAudio)) {
      Label("静音播放保活", systemImage: "speaker.slash")
    }
    .disabled(!enabled)
    .accessibilityIdentifier("magpie.settings.silentAudio")
    if enabled && !service.audioStatus.isEmpty {
      Text(service.audioStatus).font(.footnote).foregroundStyle(.secondary)
    }
    Toggle(isOn: Binding(get: { enabled && service.location }, set: service.setLocation)) {
      Label("定位保活", systemImage: "location")
    }
    .disabled(!enabled)
    .accessibilityIdentifier("magpie.settings.location")
    if enabled && !service.locationStatus.isEmpty {
      Text(service.locationStatus).font(.footnote).foregroundStyle(.secondary)
    }
  }
}
