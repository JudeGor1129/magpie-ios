import SwiftUI

@main
@MainActor
struct MagpieNativeApp: App {
  init() {
    NativePalette.installTabDefaults()
  }

  var body: some Scene {
    WindowGroup {
      if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil && ProcessInfo.processInfo.environment["MAGPIE_UI_TEST"] == nil {
        Color.clear
      } else {
        NativeRootView()
      }
    }
  }
}
