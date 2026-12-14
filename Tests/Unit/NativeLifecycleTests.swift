import XCTest
@testable import Magpie

final class NativeLifecycleTests: XCTestCase {
  @MainActor
  func testGatewayContinuationAutomationDefaultsOnAndPersistsChanges() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }

    prefs.set(false, forKey: "magpie.background.gateway")
    prefs.set(false, forKey: "backgroundGraceEnabled")
    prefs.set(false, forKey: "keepScreenAwakeForLocalService")

    let continuation: NativeGatewayContinuation = NativeGatewayContinuation(defaults: prefs)
    XCTAssertTrue(continuation.automatic)
    XCTAssertTrue(prefs.bool(forKey: "backgroundGraceEnabled"))
    XCTAssertTrue(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))
    continuation.setAutomatic(false)
    XCTAssertFalse(continuation.automatic)
    XCTAssertEqual(continuation.status, "自动锁屏处理已暂停。")

    let restored: NativeGatewayContinuation = NativeGatewayContinuation(defaults: prefs)
    XCTAssertFalse(restored.automatic)
    restored.setAutomatic(true)
    XCTAssertTrue(restored.automatic)
    XCTAssertEqual(restored.status, "自动锁屏处理已启用，等待本机服务运行。")
  }

  func testGatewayProgressTracksCompletedRequestsWithoutIncreasingBatch() throws {
    var progress: NativeGatewayProgress = try XCTUnwrap(NativeGatewayProgress(count: 3))
    progress.observe(2)
    XCTAssertEqual(progress.finished, 1)
    progress.observe(5)
    XCTAssertEqual(progress.pending, 2)
    progress.observe(0)
    XCTAssertEqual(progress.finished, 3)
    XCTAssertNil(NativeGatewayProgress(count: 0))
  }

  func testBackgroundExecutionRequiresEnabledPendingWorkAndOneAttempt() {
    XCTAssertTrue(NativeLifecyclePolicy.canBeginBackgroundExecution(
      backgroundGraceEnabled: true,
      localServiceIsRunning: true,
      appIsBackgrounded: true,
      hasPendingLocalWork: true,
      isSystemBrowserHandoff: false,
      alreadyAttemptedThisActivation: false
    ))
    XCTAssertFalse(NativeLifecyclePolicy.canBeginBackgroundExecution(
      backgroundGraceEnabled: true,
      localServiceIsRunning: true,
      appIsBackgrounded: true,
      hasPendingLocalWork: false,
      isSystemBrowserHandoff: false,
      alreadyAttemptedThisActivation: false
    ))
    XCTAssertFalse(NativeLifecyclePolicy.canBeginBackgroundExecution(
      backgroundGraceEnabled: true,
      localServiceIsRunning: true,
      appIsBackgrounded: true,
      hasPendingLocalWork: true,
      isSystemBrowserHandoff: false,
      alreadyAttemptedThisActivation: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.canBeginBackgroundExecution(
      backgroundGraceEnabled: false,
      localServiceIsRunning: true,
      appIsBackgrounded: true,
      hasPendingLocalWork: true,
      isSystemBrowserHandoff: false,
      alreadyAttemptedThisActivation: false
    ))
  }

  func testSystemBrowserHandoffRequiresLocalForegroundService() {
    XCTAssertTrue(NativeLifecyclePolicy.canPrepareSystemBrowserHandoff(
      backgroundGraceEnabled: true,
      appIsForeground: true,
      localServiceIsRunning: true,
      sourceIsLocal: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.canPrepareSystemBrowserHandoff(
      backgroundGraceEnabled: true,
      appIsForeground: false,
      localServiceIsRunning: true,
      sourceIsLocal: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.canPrepareSystemBrowserHandoff(
      backgroundGraceEnabled: true,
      appIsForeground: true,
      localServiceIsRunning: true,
      sourceIsLocal: false
    ))
  }

  func testBackgroundWindowIgnoresDuplicateAndStaleCompletions() {
    var window: NativeBackgroundExecutionWindow = NativeBackgroundExecutionWindow()
    let first: Int = try! XCTUnwrap(window.begin())
    XCTAssertNil(window.begin())
    XCTAssertTrue(window.finish(generation: first))
    let second: Int = try! XCTUnwrap(window.begin())
    XCTAssertNotEqual(first, second)
    XCTAssertFalse(window.finish(generation: first))
    XCTAssertTrue(window.isActive)
    XCTAssertTrue(window.finish(generation: second))
    XCTAssertFalse(window.isActive)
  }

  func testSharedWebRequestCountsAsPendingLocalWorkWithoutPolling() {
    XCTAssertTrue(NativeLifecyclePolicy.hasPendingLocalWork(
      localServiceIsRunning: true,
      pageIsLocal: false,
      pageIsLoading: false,
      configurationWriteActive: false,
      pluginImportActive: false,
      sharedWebRequestActive: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.hasPendingLocalWork(
      localServiceIsRunning: true,
      pageIsLocal: false,
      pageIsLoading: false,
      configurationWriteActive: false,
      pluginImportActive: false,
      sharedWebRequestActive: false
    ))
    XCTAssertFalse(NativeLifecyclePolicy.hasPendingLocalWork(
      localServiceIsRunning: false,
      pageIsLocal: true,
      pageIsLoading: true,
      configurationWriteActive: true,
      pluginImportActive: true,
      sharedWebRequestActive: true
    ))
  }

  func testForegroundRecoveryPreservesAnExistingPage() {
    XCTAssertEqual(
      NativeLifecyclePolicy.foregroundPageAction(currentPageExists: true, localPageCanBeRestored: true),
      .preserveCurrentPage
    )
    XCTAssertEqual(
      NativeLifecyclePolicy.foregroundPageAction(currentPageExists: false, localPageCanBeRestored: true),
      .restoreMissingLocalPage
    )
    XCTAssertEqual(
      NativeLifecyclePolicy.foregroundPageAction(currentPageExists: false, localPageCanBeRestored: false),
      .preserveCurrentPage
    )
  }

  func testIdleTimerRequiresPreferenceForegroundAndRunningService() {
    XCTAssertTrue(NativeLifecyclePolicy.shouldDisableIdleTimer(
      preferenceEnabled: true,
      appIsForeground: true,
      localServiceIsRunning: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.shouldDisableIdleTimer(
      preferenceEnabled: false,
      appIsForeground: true,
      localServiceIsRunning: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.shouldDisableIdleTimer(
      preferenceEnabled: true,
      appIsForeground: false,
      localServiceIsRunning: true
    ))
    XCTAssertFalse(NativeLifecyclePolicy.shouldDisableIdleTimer(
      preferenceEnabled: true,
      appIsForeground: true,
      localServiceIsRunning: false
    ))
  }

  func testSystemBudgetAndUnknownBudgetFallback() {
    XCTAssertEqual(NativeLifecyclePolicy.graceRemaining(system: 75, elapsed: 26), 73.5)
    XCTAssertEqual(NativeLifecyclePolicy.graceRemaining(system: 1, elapsed: 1), 0)
    XCTAssertEqual(NativeLifecyclePolicy.graceRemaining(system: .greatestFiniteMagnitude, elapsed: 8), 17)
    XCTAssertEqual(NativeLifecyclePolicy.graceRemaining(system: .infinity, elapsed: 30), 0)
  }

  func testUnknownBackgroundBudgetUsesFiniteFallback() {
    XCTAssertEqual(NativeLifecyclePolicy.fallbackBackgroundExecutionDuration, 25)
    XCTAssertEqual(NativeLifecyclePolicy.graceRemaining(system: .greatestFiniteMagnitude, elapsed: 8), 17)
    XCTAssertLessThanOrEqual(NativeLifecyclePolicy.fallbackBackgroundExecutionDuration, 30)
  }
}
