import XCTest

private extension XCUIElement {
  func magpieTimingWait<Value: Equatable>(for keyPath: KeyPath<XCUIElement, Value>, toEqual expected: Value, timeout: TimeInterval) -> Bool {
    let predicate = NSPredicate { _, _ in self[keyPath: keyPath] == expected }
    return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
  }
}

final class PageTiming: XCTestCase {
  func testPageTiming() {
    continueAfterFailure = false
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    let now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    let start: Double = now()
    app.launch()
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    let heading: XCUIElement = app.staticTexts["magpie.web.pageTitle"].firstMatch
    XCTAssertTrue(reload.magpieTimingWait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(heading.magpieTimingWait(for: \.label, toEqual: "供应商", timeout: 20))
    let ready: Double = now() - start
    let tabs: XCUIElement = app.tabBars.firstMatch
    let modern: Bool = tabs.buttons["插件"].exists
    let menu: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    var open: [Double] = []
    var close: [Double] = []
    for _ in 0..<4 {
      let begin: Double = now()
      if modern {
        let pluginTab: XCUIElement = tabs.buttons["插件"]
        XCTAssertTrue(pluginTab.magpieTimingWait(for: \.isHittable, toEqual: true, timeout: 20))
        pluginTab.tap()
      } else {
        menu.tap()
        let item: XCUIElement = app.buttons["插件管理与运行"].firstMatch
        if !item.waitForExistence(timeout: 4), menu.isHittable { menu.tap() }
        item.tap()
      }
      let discover: XCUIElement = app.webViews.switches["发现"].firstMatch
      let discoverReady: Bool = discover.magpieTimingWait(for: \.isHittable, toEqual: true, timeout: 40)
      guard discoverReady else {
        let pluginTab: XCUIElement = tabs.buttons["插件"]
        let menuValue: String = app.buttons["magpie.web.instanceMenu"].value as? String ?? "nil"
        let state = "modern=\(modern), pluginTabExists=\(pluginTab.exists), pluginTabSelected=\(pluginTab.isSelected), discoverExists=\(discover.exists), discoverHittable=\(discover.isHittable), pageTitle=\(heading.label), status=\(menuValue)"
        let note = XCTAttachment(string: state + "\n\n" + app.debugDescription)
        note.name = "PageTiming-Plugin-Not-Ready"
        note.lifetime = .keepAlways
        add(note)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "PageTiming-Plugin-Not-Ready-Screenshot"
        image.lifetime = .keepAlways
        add(image)
        print("MAGPIE_TIMING_FAILURE \(state)")
        XCTFail("Plugin page did not become hittable; \(state)")
        return
      }
      let loaded: Double = now()
      open.append(loaded - begin)
      if modern { tabs.buttons["Magpie"].tap() }
      else { app.buttons["magpie.plugins.dismiss"].firstMatch.tap() }
      if modern {
        XCTAssertTrue(tabs.buttons["Magpie"].magpieTimingWait(for: \.isSelected, toEqual: true, timeout: 60))
      } else {
        XCTAssertTrue(app.buttons["magpie.plugins.dismiss"].firstMatch.magpieTimingWait(for: \.exists, toEqual: false, timeout: 60))
      }
      XCTAssertTrue(heading.magpieTimingWait(for: \.label, toEqual: "供应商", timeout: 20))
      XCTAssertTrue(reload.magpieTimingWait(for: \.isEnabled, toEqual: true, timeout: 60))
      let onScreen: NSPredicate = NSPredicate { _, _ in
        guard reload.exists, heading.exists else { return false }
        let frame: CGRect = reload.frame
        return !frame.isEmpty && app.frame.contains(frame) && app.frame.intersects(heading.frame)
      }
      let visible: XCTNSPredicateExpectation = XCTNSPredicateExpectation(predicate: onScreen, object: reload)
      XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 60), .completed)
      XCTAssertTrue(reload.magpieTimingWait(for: \.isHittable, toEqual: true, timeout: 60))
      close.append(now() - loaded)
    }
    print("MAGPIE_TIMING {\"independent\":\(modern),\"launch\":\(ready),\"open\":\(open),\"return\":\(close)}")
    app.terminate()
  }
}
