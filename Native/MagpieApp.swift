import SwiftUI

@main
struct MagpieNativeApp: App {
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
