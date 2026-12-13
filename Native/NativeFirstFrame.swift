import SwiftUI
import UIKit
import WebKit

@MainActor
final class NativeFirstFrame {
  private weak var view: WKWebView?
  private var cover: UIView?
  private var generation: Int = 0
  private var fallback: Task<Void, Never>?
  private(set) var shown: Bool = false

  func attach(_ webView: WKWebView) {
    view = webView
    protect()
  }

  func protect() {
    guard let view else { return }
    generation += 1
    fallback?.cancel()
    shown = false
    cover?.removeFromSuperview()
    let underlay: UIView = UIView(frame: view.bounds)
    underlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    underlay.backgroundColor = NativePalette.uiBackground
    underlay.isUserInteractionEnabled = true
    underlay.accessibilityIdentifier = "magpie.web.preparing"
    let spinner: UIActivityIndicatorView = UIActivityIndicatorView(style: .medium)
    spinner.center = CGPoint(x: underlay.bounds.midX, y: underlay.bounds.midY)
    spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
    spinner.startAnimating()
    underlay.addSubview(spinner)
    view.addSubview(underlay)
    cover = underlay
  }

  func beginNavigation() {
    generation += 1
    fallback?.cancel()
    if let view, let cover { view.bringSubviewToFront(cover) }
  }

  func revealWhenPainted() {
    guard !shown, let view, let cover else { return }
    view.bringSubviewToFront(cover)
    let next: Int = generation
    fallback?.cancel()
    fallback = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 1_200_000_000)
      if !Task.isCancelled { self?.reveal(generation: next) }
    }
    view.magpieScript(Self.paintScript) { [weak self] result in
      guard case .success = result else { return }
      self?.reveal(generation: next)
    }
  }

  private func reveal(generation next: Int) {
    guard generation == next, !shown, let cover else { return }
    fallback?.cancel()
    shown = true
    self.cover = nil
    cover.isUserInteractionEnabled = false
    if UIAccessibility.isReduceMotionEnabled {
      cover.removeFromSuperview()
    } else {
      UIView.animate(withDuration: 0.24, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
        cover.alpha = 0
      } completion: { _ in
        cover.removeFromSuperview()
      }
    }
  }

  func detach() {
    generation += 1
    fallback?.cancel()
    cover?.removeFromSuperview()
    cover = nil
    view = nil
  }

  static let paintScript: String = """
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))
  return true
  """
}
