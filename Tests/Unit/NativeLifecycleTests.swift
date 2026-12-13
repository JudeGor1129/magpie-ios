import XCTest
@testable import Magpie

final class NativeLifecycleTests: XCTestCase {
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
