import SwiftUI
import UIKit

extension View {
  func nativeUpdatePrompt(_ center: NativeUpdateCenter, blocked: Bool = false) -> some View {
    modifier(NativeUpdatePromptModifier(center: center, blocked: blocked))
  }
}

private final class NativeUpdateWindow {
  weak var anchor: UIView?

  @MainActor
  var available: Bool {
    guard let window: UIWindow = anchor?.window, window.isKeyWindow,
          window.windowScene?.activationState == .foregroundActive,
          let root: UIViewController = window.rootViewController,
          root.viewIfLoaded?.window === window else { return false }
    return root.presentedViewController == nil && root.transitionCoordinator == nil && !root.isBeingDismissed
  }
}

private struct NativeUpdateAnchor: UIViewRepresentable {
  let window: NativeUpdateWindow

  func makeUIView(context: Context) -> UIView {
    let view: UIView = UIView()
    view.isUserInteractionEnabled = false
    window.anchor = view
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {
    window.anchor = uiView
  }
}

private struct NativeUpdatePromptModifier: ViewModifier {
  @ObservedObject var center: NativeUpdateCenter
  let blocked: Bool
  @Environment(\.scenePhase) private var phase: ScenePhase
  @Environment(\.dynamicTypeSize) private var textSize: DynamicTypeSize
  @State private var window: NativeUpdateWindow = NativeUpdateWindow()
  @State private var candidate: UUID?
  @State private var appeared: UUID?

  private var waitingID: UUID? {
    guard phase == .active, !blocked, center.prompt?.id != appeared else { return nil }
    return center.prompt?.id
  }

  private var selection: Binding<NativeUpdateCenter.Prompt?> {
    let prompt: NativeUpdateCenter.Prompt? = center.prompt
    return Binding(get: {
      prompt?.id == candidate ? prompt : nil
    }, set: { value in
      guard value == nil, let prompt, candidate == prompt.id else { return }
      candidate = nil
      if appeared == prompt.id { center.dismiss(prompt) }
    })
  }

  func body(content: Content) -> some View {
    content
      .background(NativeUpdateAnchor(window: window).frame(width: 0, height: 0))
      .magpieOnChange(of: blocked) { _, busy in
        if busy {
          candidate = nil
          appeared = nil
        }
      }
      .task(id: waitingID) { await presentWhenAvailable() }
      .sheet(item: selection) { item in
        NavigationStack {
          NativeUpdateDetail(release: item.release) { choice in
            center.dismiss(item, choice: choice)
          }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("关闭") { center.dismiss(item) }
            }
          }
        }
        .tint(.indigo)
        .magpieSheet()
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
          if candidate == item.id { appeared = item.id }
        }
      }
  }

  @MainActor
  private func presentWhenAvailable() async {
    guard let id: UUID = waitingID else { return }
    do {
      while !Task.isCancelled {
        try await Task.sleep(nanoseconds: 300_000_000)
        guard center.prompt?.id == id, appeared != id else { return }
        guard window.available else { continue }
        candidate = id
        try await Task.sleep(nanoseconds: 1_200_000_000)
        guard appeared != id else { return }
        if candidate == id { candidate = nil }
      }
    } catch {
      if appeared != id && candidate == id { candidate = nil }
    }
  }
}
