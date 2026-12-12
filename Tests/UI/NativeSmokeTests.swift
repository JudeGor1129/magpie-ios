import XCTest

final class NativeSmokeTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  func testLocalCoreStartsAndRealWebUIResponds() {
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launch()
    XCTAssertEqual(app.tabBars.buttons.count, 3)
    XCTAssertFalse(app.tabBars.buttons["插件"].exists)
    let web: XCUIElement = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 20))
    let reload: XCUIElement = app.buttons["刷新"]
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
    let pluginInfo: XCUIElement = app.buttons["插件运行说明"]
    XCTAssertTrue(pluginInfo.waitForExistence(timeout: 10))
    pluginInfo.tap()
    XCTAssertTrue(app.alerts.staticTexts["本机可运行编译内置的 Go 插件与由 moejs 执行、导出受支持钩子或策略的网关中间件。moejs 不提供 Node/Bun API；OpenCode/pi、异步钩子、插件工具和页面服务需由远程实例运行，npm/Git 安装器也需要远程主机上的 Bun。"].waitForExistence(timeout: 10))
    app.alerts.buttons["知道了"].tap()
    app.buttons["magpie.plugins.dismiss"].tap()
    app.tabBars.buttons["连接"].tap()
    XCTAssertTrue(app.navigationBars["连接"].waitForExistence(timeout: 10))
    app.tabBars.buttons["设置"].tap()
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
    let status: XCUIElement = app.descendants(matching: .any)["magpie.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 10))
    XCTAssertEqual(status.value as? String, "本地服务运行中")
  }
}
