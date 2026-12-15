import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import Magpie

final class NativeAppearanceTests: XCTestCase {
  @MainActor
  func testServiceColorsMatchLightAndDarkPalette() throws {
    for (mode, rgb) in [(UIUserInterfaceStyle.light, [244, 244, 246]), (.dark, [26, 26, 30])] {
      let traits: UITraitCollection = UITraitCollection(userInterfaceStyle: mode)
      let color: UIColor = NativePalette.uiBackground.resolvedColor(with: traits)
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
      XCTAssertEqual([red, green, blue].map { Int(($0 * 255).rounded()) }, rgb)
      XCTAssertEqual(alpha, 1)
    }
    XCTAssertNil(NativePageTheme.system.scheme)
    XCTAssertEqual(NativePageTheme.dark.scheme, .dark)
    XCTAssertEqual(NativePageTheme.light.scheme, .light)
  }

  @MainActor
  func testFirstFrameCoverSurvivesStaleRevealAndThenClears() async throws {
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let frame: NativeFirstFrame = NativeFirstFrame()
    frame.attach(web)
    let cover: UIView = try XCTUnwrap(web.subviews.first { $0.accessibilityIdentifier == "magpie.web.preparing" })
    XCTAssertEqual(cover.frame, web.bounds)
    XCTAssertEqual(cover.backgroundColor, NativePalette.uiBackground)
    frame.revealWhenPainted()
    frame.beginNavigation()
    try await Task.sleep(nanoseconds: 1_400_000_000)
    XCTAssertFalse(frame.shown)
    frame.revealWhenPainted()
    for _ in 0..<60 where cover.superview != nil { try await Task.sleep(nanoseconds: 100_000_000) }
    XCTAssertTrue(frame.shown)
    XCTAssertNil(cover.superview)
    frame.protect()
    XCTAssertFalse(frame.shown)
    frame.detach()
    XCTAssertFalse(web.subviews.contains { $0.accessibilityIdentifier == "magpie.web.preparing" })
  }

  func testActiveConnectionIsPinnedOnlyInsideFilteredResults() {
    let one: NativeConnection = NativeConnection(name: "工作", endpoint: "https://one.example.org")
    let two: NativeConnection = NativeConnection(name: "居家", endpoint: "https://two.example.org")
    let source: [NativeConnection] = [one, two]
    XCTAssertEqual(NativeConnection.visible(source, activeID: two.id, filter: "").map(\.id), [two.id, one.id])
    XCTAssertEqual(NativeConnection.visible(source, activeID: two.id, filter: " ONE ").map(\.id), [one.id])
    XCTAssertEqual(NativeConnection.visible(source, activeID: nil, filter: "居家").map(\.id), [two.id])
    XCTAssertTrue(NativeConnection.visible(source, activeID: two.id, filter: "未知").isEmpty)
  }

  func testRequestProgressDoesNotExpandToLaterRequests() throws {
    XCTAssertNil(NativeGatewayProgress(count: 0))
    var batch: NativeGatewayProgress = try XCTUnwrap(NativeGatewayProgress(count: 3))
    batch.observe(2)
    batch.observe(4)
    XCTAssertEqual(batch.finished, 1)
    batch.observe(0)
    batch.observe(3)
    XCTAssertEqual(batch.finished, 3)
  }

  func testPageLoadingOnlyQualifiesForLocalForegroundHandoff() {
    for local: Bool in [true, false] {
      for loading: Bool in [true, false] {
        let eligible: Bool = NativeLifecyclePolicy.hasPendingLocalWork(localServiceIsRunning: true, pageIsLocal: local, pageIsLoading: loading, configurationWriteActive: false, pluginImportActive: false)
        XCTAssertEqual(eligible, local && loading)
      }
    }
  }
}
