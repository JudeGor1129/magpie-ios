import XCTest

final class NativeSmokeTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }

  private func assertPage(_ title: String, in app: XCUIApplication) {
    let heading = app.staticTexts["magpie.web.pageTitle"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 15))
    XCTAssertTrue(heading.wait(for: \.label, toEqual: title, timeout: 20))
    XCTAssertFalse(heading.frame.isEmpty)
    XCTAssertTrue(app.frame.intersects(heading.frame))
  }

  func testPageMenuWebNavigationBackAndReload() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    let web = app.webViews.firstMatch
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    let menu = app.buttons["magpie.web.instanceMenu"].firstMatch
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    XCTAssertTrue(reload.waitForExistence(timeout: 60))
    XCTAssertTrue(web.waitForExistence(timeout: 60))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("供应商", in: app)
    XCTAssertFalse(web.staticTexts["没有找到 Agent"].exists)
    XCTAssertFalse(web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "安装其他 Agent")).firstMatch.exists)
    menu.tap()
    XCTAssertTrue(app.buttons["供应商"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["智能体"].exists)
    capture(app, "Magpie-Local-Providers-Menu")
    app.buttons["路由"].firstMatch.tap()
    assertPage("路由", in: app)
    checkRoutingLinks(in: app)
  }

  private func checkRoutingLinks(in app: XCUIApplication) {
    let web = app.webViews.firstMatch
    let menu = app.buttons["magpie.web.instanceMenu"].firstMatch
    let settings = web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", "设置", "rtToSet")).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    assertPage("网页设置", in: app)
    capture(app, "Magpie-Web-Settings")
    menu.tap()
    app.buttons["返回上一页"].firstMatch.tap()
    assertPage("路由", in: app)
    let groups = web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", "路由组", "rtToGroups")).firstMatch
    XCTAssertTrue(groups.waitForExistence(timeout: 15))
    groups.tap()
    assertPage("路由组", in: app)
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    reload.tap()
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("路由组", in: app)
    menu.tap()
    XCTAssertTrue(app.buttons["路由组"].firstMatch.waitForExistence(timeout: 10))
    capture(app, "Magpie-Groups-Menu-After-Reload")
    app.buttons["供应商"].firstMatch.tap()
    assertPage("供应商", in: app)
  }

  private func launchProviders(_ appearance: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = appearance
    app.launch()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60))
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("供应商", in: app)
    return app
  }

  func testProvidersViewportFullscreenAndTabRecovery() {
    let app = launchProviders("light")
    let web = app.webViews.firstMatch
    let tabs = app.tabBars.firstMatch
    let enter = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "magpie.web.enterFullscreen", "全屏浏览")).firstMatch
    let close = app.buttons["magpie.web.exitFullscreen"].firstMatch
    let addProvider: XCUIElement = web.buttons.matching(NSPredicate(format: "identifier == %@ OR label CONTAINS %@ OR label == %@", "addProvider", "添加供应商", "自定义供应商")).firstMatch
    XCTAssertTrue(addProvider.wait(for: \.isHittable, toEqual: true, timeout: 20))
    XCTAssertTrue(tabs.waitForExistence(timeout: 10))
    XCTAssertLessThanOrEqual(addProvider.frame.maxY, tabs.buttons["Magpie"].frame.minY)
    XCTAssertLessThanOrEqual(tabs.buttons["Magpie"].frame.minY - web.frame.maxY, 30)
    let originalHeight = web.frame.height
    capture(app, "Magpie-Providers-Tab-Spacing")
    let menu: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    let menuItem: XCUIElement = app.buttons["本机 Magpie"].firstMatch
    for _ in 0..<2 {
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      if !enter.waitForExistence(timeout: 5), !menuItem.exists, menu.isHittable {
        capture(app, "Magpie-Providers-Menu-Closed")
        menu.tap()
      }
      XCTAssertTrue(enter.wait(for: \.isHittable, toEqual: true, timeout: 10))
      enter.tap()
      XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 10))
      XCTAssertTrue(tabs.buttons["Magpie"].firstMatch.waitForNonExistence(timeout: 10))
      XCTAssertGreaterThan(web.frame.height, originalHeight + 44)
      XCTAssertTrue(addProvider.isHittable)
      capture(app, "Magpie-Providers-Fullscreen")
      close.tap()
      XCTAssertTrue(tabs.buttons["Magpie"].wait(for: \.isHittable, toEqual: true, timeout: 10))
      XCTAssertEqual(tabs.buttons.count, 3)
      assertPage("供应商", in: app)
      XCTAssertEqual(web.frame.height, originalHeight, accuracy: 2)
    }
    capture(app, "Magpie-Providers-Tabs-Restored")
  }

  func testCompactPluginWebTabsAndReturnToProviders() {
    let app = launchProviders("dark")
    app.buttons["magpie.web.instanceMenu"].firstMatch.tap()
    app.buttons["插件管理与运行"].firstMatch.tap()
    let mode = app.segmentedControls["magpie.plugins.mode"].firstMatch
    XCTAssertTrue(mode.waitForExistence(timeout: 10))
    let web = app.webViews.containing(.switch, identifier: "发现").firstMatch
    let installed = web.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "已安装")).firstMatch
    capture(app, "Magpie-Plugin-Entry")
    XCTAssertTrue(installed.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertGreaterThan(web.frame.height, app.frame.height * 0.70)
    XCTAssertGreaterThanOrEqual(installed.frame.minY, mode.frame.maxY)
    XCTAssertLessThan(installed.frame.minY - mode.frame.maxY, 64)
    XCTAssertTrue(app.buttons["magpie.plugins.importLocal"].firstMatch.isHittable)
    capture(app, "Magpie-Plugins-Dark-Installed")
    web.switches["内置"].firstMatch.tap()
    let search = web.searchFields.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索插件")).firstMatch
    XCTAssertTrue(search.waitForNonExistence(timeout: 10))
    capture(app, "Magpie-Plugins-Built-In")
    web.switches["发现"].firstMatch.tap()
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 15))
    XCTAssertTrue(web.frame.contains(CGPoint(x: search.frame.midX, y: search.frame.midY)))
    capture(app, "Magpie-Plugins-Discover")
    installed.tap()
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10))
    app.buttons["magpie.plugins.dismiss"].firstMatch.tap()
    XCTAssertTrue(mode.waitForNonExistence(timeout: 10))
    assertPage("供应商", in: app)
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(app.tabBars.buttons["Magpie"].isSelected)
    capture(app, "Magpie-After-Plugin-Dismiss")
  }

  func testInlineTitlesStayVisibleOnTabChangesAndScroll() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    for name in ["连接", "设置"] {
      app.tabBars.buttons[name].tap()
      let bar = app.navigationBars[name].firstMatch
      let title = bar.staticTexts[name].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 10))
      XCTAssertTrue(bar.frame.contains(CGPoint(x: title.frame.midX, y: title.frame.midY)))
      capture(app, "Magpie-\(name)-Inline")
      app.swipeUp()
      XCTAssertTrue(title.waitForExistence(timeout: 5))
      XCTAssertTrue(bar.frame.contains(CGPoint(x: title.frame.midX, y: title.frame.midY)))
    }
    let home: XCUIElement = app.tabBars.buttons["Magpie"].firstMatch
    if !home.isHittable {
      app.swipeDown()
      if !home.wait(for: \.isHittable, toEqual: true, timeout: 4) {
        app.tabBars.buttons["设置"].firstMatch.tap()
      }
    }
    XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
    home.tap()
    assertPage("供应商", in: app)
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
    XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "完整 Bun")).firstMatch.exists)
    let help = app.buttons["magpie.plugins.help"].firstMatch
    XCTAssertTrue(help.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertLessThan(abs(pluginMode.frame.midY - localPluginImport.frame.midY), 12)
    XCTAssertLessThan(abs(help.frame.midY - pluginMode.frame.midY), 12)
    help.tap()
    let closeHelp = app.buttons["magpie.plugins.help.dismiss"].firstMatch
    XCTAssertTrue(closeHelp.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Bun 请求钩子")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "完整 Bun")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", ".bundle.js")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts["magpie.plugins.localStatus"].firstMatch.exists)
    capture(app, "Magpie-Plugin-Import-Guide")
    closeHelp.tap()
    XCTAssertTrue(help.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(app.webViews.switches["发现"].firstMatch.waitForExistence(timeout: 25))
    capture(app, "Magpie-Local-Plugins")
    app.segmentedControls.buttons["远程实例"].tap()
    XCTAssertTrue(app.staticTexts["没有已保存的远程实例"].waitForExistence(timeout: 10))
    XCTAssertFalse(localPluginImport.exists)
    capture(app, "Magpie-Plugin-Remote-Empty")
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
    if #available(iOS 26.0, *) {
      let automaticGateway: XCUIElement = app.switches["magpie.settings.autoGatewayContinuation"].firstMatch
      XCTAssertTrue(automaticGateway.waitForExistence(timeout: 5))
      XCTAssertFalse(automaticGateway.isEnabled)
      XCTAssertTrue(app.staticTexts["magpie.settings.continueStatus"].exists)
    }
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

  func testMobileLibraryExposesAllFifteenSections() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    let web = app.webViews.firstMatch
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 60))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    app.buttons["magpie.web.instanceMenu"].tap()
    let library: XCUIElement = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "magpie.web.library", "资源库")).firstMatch
    XCTAssertTrue(library.waitForExistence(timeout: 10))
    library.tap()
    assertPage("资源库", in: app)
    let menu: XCUIElement = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "资源库:", "Library:")).firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 20))
    menu.tap()
    let sections: [String] = ["指令", "记忆", "MCP 服务", "技能", "钩子", "环境变量", "子智能体", "斜杠命令", "规则", "Claude 插件", "RTK", "billion-context", "context-mode", "Pi 包", "omp 插件"]
    for section: String in sections {
      let item: XCUIElement = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", section)).firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), "缺少资源库分区：\(section)")
    }
    capture(app, "Magpie-Mobile-Library-15-Sections")
    web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "环境变量")).firstMatch.tap()
    XCTAssertTrue(web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "仅可复制或导出变量名")).firstMatch.waitForExistence(timeout: 15))
    capture(app, "Magpie-Mobile-Library-Environment")
  }
}
