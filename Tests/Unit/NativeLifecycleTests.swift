import XCTest
@testable import Magpie

final class NativeLifecycleTests: XCTestCase {
  @MainActor
  func testSystemLiveActivityRequiresExplicitOptInAndPersistsChanges() throws {
    let name: String = "magpie.test.\(UUID().uuidString)"
    let prefs: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }

    prefs.set(false, forKey: "magpie.background.gateway")
    prefs.set(false, forKey: "backgroundGraceEnabled")
    prefs.set(false, forKey: "keepScreenAwakeForLocalService")

    let continuation: NativeGatewayContinuation = NativeGatewayContinuation(defaults: prefs)
    XCTAssertFalse(continuation.allowsSystemTask)
    XCTAssertFalse(prefs.bool(forKey: "backgroundGraceEnabled"))
    XCTAssertFalse(prefs.bool(forKey: "keepScreenAwakeForLocalService"))
    XCTAssertTrue(prefs.bool(forKey: "magpie.background.lockScreenAutoEnabledMigrated"))
    continuation.setAllowsSystemTask(true)
    XCTAssertTrue(continuation.allowsSystemTask)
    XCTAssertEqual(continuation.status, "已允许；点按按钮可提交当前模型请求。")
    continuation.setAllowsSystemTask(false)
    XCTAssertFalse(continuation.allowsSystemTask)

    let restored: NativeGatewayContinuation = NativeGatewayContinuation(defaults: prefs)
    XCTAssertFalse(restored.allowsSystemTask)
    restored.setAllowsSystemTask(true)
    XCTAssertTrue(restored.allowsSystemTask)
    XCTAssertEqual(restored.status, "已允许；点按按钮可提交当前模型请求。")
  }

  func testSystemContinuationRequiresExplicitUserPermissionAndWork() {
    XCTAssertTrue(NativeLifecyclePolicy.shouldStartGatewayContinuation(userRequested: true, systemTaskAllowed: true, hasPendingGatewayWork: true))
    XCTAssertFalse(NativeLifecyclePolicy.shouldStartGatewayContinuation(userRequested: false, systemTaskAllowed: true, hasPendingGatewayWork: true))
    XCTAssertFalse(NativeLifecyclePolicy.shouldStartGatewayContinuation(userRequested: true, systemTaskAllowed: false, hasPendingGatewayWork: true))
    XCTAssertFalse(NativeLifecyclePolicy.shouldStartGatewayContinuation(userRequested: true, systemTaskAllowed: true, hasPendingGatewayWork: false))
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

  func testSystemBudgetDoesNotInventUnknownExpiration() throws {
    XCTAssertEqual(try XCTUnwrap(NativeLifecyclePolicy.graceRemaining(system: 75)), 73.5)
    XCTAssertEqual(try XCTUnwrap(NativeLifecyclePolicy.graceRemaining(system: 1)), 0)
    XCTAssertNil(NativeLifecyclePolicy.graceRemaining(system: .greatestFiniteMagnitude))
    XCTAssertNil(NativeLifecyclePolicy.graceRemaining(system: .infinity))
  }
}
