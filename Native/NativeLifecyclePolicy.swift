import Foundation

struct NativeBackgroundExecutionWindow {
  private(set) var activeGeneration: Int?
  private var nextGeneration: Int = 0

  var isActive: Bool {
    activeGeneration != nil
  }

  mutating func begin() -> Int? {
    guard activeGeneration == nil else { return nil }
    nextGeneration += 1
    activeGeneration = nextGeneration
    return nextGeneration
  }

  mutating func finish(generation: Int) -> Bool {
    guard activeGeneration == generation else { return false }
    activeGeneration = nil
    return true
  }
}

enum NativeBackgroundExecutionPurpose: Equatable {
  case localWork
  case systemBrowserHandoff
}

enum NativeForegroundPageAction: Equatable {
  case preserveCurrentPage
  case restoreMissingLocalPage
}

enum NativeLifecyclePolicy {
  static func graceRemaining(system: TimeInterval) -> TimeInterval? {
    guard system.isFinite, system < TimeInterval.greatestFiniteMagnitude else { return nil }
    return max(0, system - 1.5)
  }

  static func shouldStartGatewayContinuation(userRequested: Bool, systemTaskAllowed: Bool, hasPendingGatewayWork: Bool) -> Bool {
    userRequested && systemTaskAllowed && hasPendingGatewayWork
  }

  static func canBeginBackgroundExecution(
    backgroundGraceEnabled: Bool,
    localServiceIsRunning: Bool,
    appIsBackgrounded: Bool,
    hasPendingLocalWork: Bool,
    isSystemBrowserHandoff: Bool,
    alreadyAttemptedThisActivation: Bool
  ) -> Bool {
    guard backgroundGraceEnabled, localServiceIsRunning, !alreadyAttemptedThisActivation else { return false }
    return appIsBackgrounded && hasPendingLocalWork || !appIsBackgrounded && isSystemBrowserHandoff
  }

  static func canPrepareSystemBrowserHandoff(
    backgroundGraceEnabled: Bool,
    appIsForeground: Bool,
    localServiceIsRunning: Bool,
    sourceIsLocal: Bool
  ) -> Bool {
    backgroundGraceEnabled && appIsForeground && localServiceIsRunning && sourceIsLocal
  }

  static func hasPendingLocalWork(
    localServiceIsRunning: Bool,
    pageIsLocal: Bool,
    pageIsLoading: Bool,
    configurationWriteActive: Bool,
    pluginImportActive: Bool,
    sharedWebRequestActive: Bool,
    gatewayRequestActive: Bool = false
  ) -> Bool {
    guard localServiceIsRunning else { return false }
    return configurationWriteActive || pluginImportActive || sharedWebRequestActive || gatewayRequestActive || pageIsLocal && pageIsLoading
  }

  static func foregroundPageAction(currentPageExists: Bool, localPageCanBeRestored: Bool) -> NativeForegroundPageAction {
    guard !currentPageExists, localPageCanBeRestored else { return .preserveCurrentPage }
    return .restoreMissingLocalPage
  }

  static func shouldDisableIdleTimer(
    preferenceEnabled: Bool,
    appIsForeground: Bool,
    localServiceIsRunning: Bool
  ) -> Bool {
    preferenceEnabled && appIsForeground && localServiceIsRunning
  }
}
