import SwiftUI
import UIKit
import WebKit

enum NativePalette {
  static let uiBackground: UIColor = adaptive(light: 0xF4F4F6, dark: 0x1A1A1E)
  static let background: Color = Color(uiColor: uiBackground)
  static let card: Color = Color(uiColor: adaptive(light: 0xFFFFFF, dark: 0x232327))
  static let inset: Color = Color(uiColor: adaptive(light: 0xF8F8FA, dark: 0x1F1F23))

  private static func adaptive(light: UInt32, dark: UInt32) -> UIColor {
    UIColor { traits in
      let rgb: UInt32 = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(
        red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255,
        alpha: 1
      )
    }
  }
}

extension View {
  func magpiePage() -> some View {
    self
      .scrollContentBackground(.hidden)
      .background(NativePalette.background.ignoresSafeArea())
  }

  @ViewBuilder
  func magpieWebEdges() -> some View {
    if #available(iOS 26.0, *) {
      self.backgroundExtensionEffect()
    } else {
      self
    }
  }

  @ViewBuilder
  func magpieFloatingControl() -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular.interactive(), in: Circle())
    } else {
      self.background(.regularMaterial, in: Circle())
    }
  }

  @ViewBuilder
  func magpieTabBehavior() -> some View {
    if #available(iOS 26.0, *) {
      self.tabBarMinimizeBehavior(.onScrollDown)
    } else {
      self
    }
  }

  func magpieSheet() -> some View {
    self
      .background(NativePalette.background.ignoresSafeArea())
      .presentationBackground(NativePalette.background)
  }
}

enum NativePageTheme: String {
  case system, light, dark

  var scheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }

  static let channel: String = "magpiePageAppearance"
  static let script: String = """
  (() => {
    const root = document.documentElement
    if (!root || !document.body?.matches('body.web.window')) return
    const report = () => {
      const theme = root.dataset.theme
      window.webkit.messageHandlers.magpiePageAppearance.postMessage(theme === 'dark' || theme === 'light' ? theme : 'system')
    }
    const observer = new MutationObserver(report)
    observer.observe(root, {attributes: true, attributeFilter: ['data-theme']})
    report()
    window.addEventListener('pageshow', report)
  })()
  """
}
