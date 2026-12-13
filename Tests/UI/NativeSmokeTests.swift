import XCTest

final class NativeSmokeTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  func testDarkStartAndLocalUsage() {
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60))
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(reload.waitForExistence(timeout: 20))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(app.descendants(matching: .any)["magpie.web.preparing"].firstMatch.waitForNonExistence(timeout: 10))
    let home: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    home.name = "Magpie-Dark-Home"
    home.lifetime = .keepAlways
    add(home)
    app.buttons["magpie.web.instanceMenu"].firstMatch.tap()
    let usage: XCUIElement = app.buttons["magpie.web.usageSummary"].firstMatch
    if usage.waitForExistence(timeout: 3) { usage.tap() } else { app.buttons["用量速览"].firstMatch.tap() }
    let calls: XCUIElement = app.descendants(matching: .any)["magpie.usage.calls"].firstMatch
    XCTAssertTrue(calls.waitForExistence(timeout: 35), app.debugDescription)
    let stats: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    stats.name = "Magpie-Dark-Usage"
    stats.lifetime = .keepAlways
    add(stats)
    app.buttons["magpie.usage.dismiss"].firstMatch.tap()
    XCTAssertTrue(reload.waitForExistence(timeout: 10))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
    app.activate()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 45))
  }

  func testLocalCoreStartsAndRealWebUIResponds() {
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "light"
    app.launch()
    XCTAssertEqual(app.tabBars.buttons.count, 3)
    XCTAssertFalse(app.tabBars.buttons["插件"].exists)
    let web: XCUIElement = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 20))
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(reload.waitForExistence(timeout: 10))
    let pageReady: XCTNSPredicateExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: reload)
    XCTAssertEqual(XCTWaiter.wait(for: [pageReady], timeout: 90), .completed)
    XCTAssertEqual(app.staticTexts["magpie.web.serviceStatus"].label, "本地服务运行中")
    XCTAssertTrue(app.staticTexts["magpie.web.pageStatus"].waitForExistence(timeout: 10))
    let screenshot: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "Magpie 本地核心、状态卡与原版 Web 界面"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    app.buttons["magpie.web.instanceMenu"].tap()
    let browser: XCUIElement = app.buttons["magpie.web.browser"].firstMatch
    if browser.waitForExistence(timeout: 2) { browser.tap() } else { app.buttons["内置浏览器"].tap() }
    let address: XCUIElement = app.textFields["magpie.browser.address"]
    XCTAssertTrue(address.waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["magpie.browser.openInSystem"].exists)
    app.buttons["magpie.browser.openInApp"].tap()
    XCTAssertTrue(app.staticTexts["magpie.browser.validation"].waitForExistence(timeout: 5))
    app.navigationBars["浏览网页"].buttons["完成"].tap()
    XCTAssertTrue(app.buttons["magpie.web.instanceMenu"].waitForExistence(timeout: 10))
    app.buttons["magpie.web.instanceMenu"].tap()
    app.buttons["插件管理与运行"].tap()
    let pluginMode: XCUIElement = app.segmentedControls["magpie.plugins.mode"]
    XCTAssertTrue(pluginMode.waitForExistence(timeout: 10), app.debugDescription)
    let localPluginImport: XCUIElement = app.buttons["magpie.plugins.importLocal"]
    XCTAssertTrue(localPluginImport.waitForExistence(timeout: 15), app.debugDescription)
    XCTAssertTrue(app.buttons["magpie.plugins.dismiss"].exists)
    XCTAssertTrue(localPluginImport.isEnabled)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "moejs 不提供 Node/Bun API")).firstMatch.exists)
    app.segmentedControls.buttons["远程实例"].tap()
    XCTAssertTrue(app.staticTexts["没有已保存的远程实例"].waitForExistence(timeout: 10))
    app.segmentedControls.buttons["本机"].tap()
    XCTAssertTrue(localPluginImport.waitForExistence(timeout: 10))
    app.buttons["magpie.plugins.dismiss"].tap()
    app.tabBars.buttons["连接"].tap()
    XCTAssertTrue(app.navigationBars["连接"].waitForExistence(timeout: 10))
    app.tabBars.buttons["设置"].tap()
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
    let status: XCUIElement = app.descendants(matching: .any)["magpie.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 10))
    XCTAssertEqual(status.value as? String, "本地服务运行中")
    let backgroundGrace: XCUIElement = app.switches["magpie.settings.backgroundGrace"]
    XCTAssertTrue(backgroundGrace.waitForExistence(timeout: 10))
    XCTAssertTrue(app.switches["magpie.settings.keepAwake"].firstMatch.waitForExistence(timeout: 5))
    let localAddress: XCUIElement = app.buttons["magpie.settings.localGateway.address"]
    XCTAssertTrue(localAddress.waitForExistence(timeout: 10))
    XCTAssertTrue(localAddress.label.hasPrefix("http://127.0.0.1:"))
    XCTAssertTrue(localAddress.label.hasSuffix("/v1"))
    XCTAssertFalse(app.staticTexts["magpie.settings.localGateway.apiKey"].exists)
    let lanToggle: XCUIElement = app.switches["magpie.settings.localGateway.enabled"].firstMatch
    if !lanToggle.exists { app.swipeUp() }
    XCTAssertTrue(lanToggle.waitForExistence(timeout: 5))
    XCTAssertFalse(lanToggle.isEnabled)
    XCTAssertTrue(app.buttons["magpie.settings.localGateway.rotateKey"].exists)
    let shareToggle: XCUIElement = app.switches["magpie.webShare.enabled"].firstMatch
    for _ in 0..<3 where !shareToggle.exists { app.swipeUp() }
    XCTAssertTrue(shareToggle.waitForExistence(timeout: 5))
    XCTAssertFalse(shareToggle.isEnabled)
    XCTAssertFalse(app.staticTexts["magpie.webShare.key"].exists)
    let settingsScreenshot: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    settingsScreenshot.name = "Magpie 手机版后台与局域网设置"
    settingsScreenshot.lifetime = .keepAlways
    add(settingsScreenshot)
  }
}
