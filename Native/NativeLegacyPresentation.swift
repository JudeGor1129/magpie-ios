import SwiftUI
import UIKit

/// Prefer SwiftUI presentation controls; on iOS 15 configure the same
/// system sheet instead of replacing it with a second presenter.
enum NativeSheetSize: Equatable {
  case medium, large, mediumAndLarge

  @available(iOS 16.0, *)
  var detents: Set<PresentationDetent> {
    switch self {
    case .medium: return [.medium]
    case .large: return [.large]
    case .mediumAndLarge: return [.medium, .large]
    }
  }

  @MainActor
  var legacyDetents: [UISheetPresentationController.Detent] {
    switch self {
    case .medium: return [.medium()]
    case .large: return [.large()]
    case .mediumAndLarge: return [.medium(), .large()]
    }
  }
}

extension View {
  @MainActor @ViewBuilder
  func magpieSheetSize(_ size: NativeSheetSize, grabber: Bool = false) -> some View {
    if #available(iOS 16.0, *) {
      presentationDetents(size.detents)
        .presentationDragIndicator(grabber ? .visible : .automatic)
    } else {
      background(NativeLegacySheetSizing(size: size, grabber: grabber).frame(width: 0, height: 0))
    }
  }

  @MainActor @ViewBuilder
  func magpieWebBars(immersive: Bool) -> some View {
    if #available(iOS 16.0, *) {
      toolbar(immersive ? .hidden : .automatic, for: .navigationBar)
        .toolbar(immersive ? .hidden : NativeWebViewport.tabVisibility, for: .tabBar)
    } else {
      navigationBarHidden(immersive)
        // Some iOS 15 tab hosts keep allocating their safe area after hiding the bar.
        .ignoresSafeArea(.container, edges: immersive ? .bottom : [])
        .background(NativeLegacyTabVisibility(hidden: immersive).frame(width: 0, height: 0))
    }
  }

  @ViewBuilder
  func magpieTitleTransition() -> some View {
    if #available(iOS 16.0, *) {
      contentTransition(.opacity)
    } else {
      self
    }
  }
}

/// Attached to the actual SwiftUI sheet, not any presented child or global window.
private struct NativeLegacySheetSizing: UIViewControllerRepresentable {
  let size: NativeSheetSize
  let grabber: Bool

  func makeUIViewController(context: Context) -> Controller {
    let controller = Controller()
    controller.size = size
    controller.grabber = grabber
    return controller
  }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.size = size
    controller.grabber = grabber
    // Updating SwiftUI can precede attachment to the presenting controller.
    DispatchQueue.main.async { [weak controller] in controller?.refresh() }
  }

  final class Controller: UIViewController {
    var size: NativeSheetSize = .large
    var grabber = false
    private weak var appliedSheet: UISheetPresentationController?
    private var appliedSize: NativeSheetSize?

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      refresh()
    }

    func refresh() {
      var owner = parent
      while let current = owner {
        if let sheet = current.sheetPresentationController, current.presentingViewController != nil {
          if appliedSheet !== sheet || appliedSize != size {
            sheet.detents = size.legacyDetents
            appliedSheet = sheet
            appliedSize = size
          }
          sheet.prefersGrabberVisible = grabber || size == .mediumAndLarge
          return
        }
        owner = current.parent
      }
    }
  }
}

private struct NativeLegacyTabVisibility: UIViewControllerRepresentable {
  let hidden: Bool

  func makeUIViewController(context: Context) -> Controller {
    let controller = Controller()
    controller.wantsHidden = hidden
    return controller
  }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.wantsHidden = hidden
    DispatchQueue.main.async { [weak controller] in controller?.refresh() }
  }

  static func dismantleUIViewController(_ controller: Controller, coordinator: Void) {
    controller.restore()
  }

  final class Controller: UIViewController {
    var wantsHidden = false
    private var appeared = false
    private weak var hiddenBar: UITabBar?
    private var oldHidden = false

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      appeared = true
      refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      appeared = false
      restore()
    }

    func refresh() {
      guard appeared, viewIfLoaded?.window != nil, wantsHidden, let host = tabBarController else {
        restore()
        return
      }
      let bar = host.tabBar
      if hiddenBar !== bar {
        restore()
        oldHidden = bar.isHidden
        hiddenBar = bar
      }
      if !bar.isHidden {
        bar.isHidden = true
        bar.superview?.setNeedsLayout()
      }
    }

    func restore() {
      guard let bar = hiddenBar else { return }
      hiddenBar = nil
      bar.isHidden = oldHidden
      bar.superview?.setNeedsLayout()
    }
  }
}
