import SwiftUI

extension Animation {
  static var magpieNavigation: Animation {
    if #available(iOS 17.0, *) { return .smooth(duration: 0.24) }
    return .spring(response: 0.24, dampingFraction: 1)
  }
}

extension View {
  @ViewBuilder
  func magpieOnChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping (Value, Value) -> Void) -> some View {
    if #available(iOS 17.0, *) {
      self.onChange(of: value, initial: initial, action)
    } else {
      self.modifier(NativeChangeModifier(value: value, initial: initial, action: action))
    }
  }
}

struct NativeChangeHistory<Value: Equatable> {
  private var previous: Value?

  mutating func update(_ value: Value, initial: Bool) -> (old: Value, new: Value)? {
    let old = previous
    previous = .some(value)
    guard let old else { return initial ? (value, value) : nil }
    return old == value ? nil : (old, value)
  }
}

private struct NativeChangeModifier<Value: Equatable>: ViewModifier {
  let value: Value
  let initial: Bool
  let action: (Value, Value) -> Void
  @State private var history = NativeChangeHistory<Value>()

  func body(content: Content) -> some View {
    content
      .onAppear { update(value) }
      .onChange(of: value, perform: update)
  }

  private func update(_ current: Value) {
    if let change = history.update(current, initial: initial) {
      action(change.old, change.new)
    }
  }
}

struct NativeUnavailableView<Heading: View, Detail: View, Actions: View>: View {
  private let heading: Heading
  private let description: Detail
  private let actions: Actions

  init(@ViewBuilder _ heading: () -> Heading, @ViewBuilder description: () -> Detail, @ViewBuilder actions: () -> Actions) {
    self.heading = heading()
    self.description = description()
    self.actions = actions()
  }

  var body: some View {
    if #available(iOS 17.0, *) {
      ContentUnavailableView { heading } description: { description } actions: { actions }
    } else if #available(iOS 16.0, *) {
      ViewThatFits(in: .vertical) {
        fallback.fixedSize(horizontal: false, vertical: true)
        ScrollView { fallback }
      }
    } else {
      fallback
    }
  }

  private var fallback: some View {
    VStack(spacing: 12) {
      heading
        .labelStyle(NativeUnavailableLabelStyle())
        .font(.title2.weight(.semibold))
      description
        .font(.body)
        .foregroundStyle(.secondary)
      actions
    }
    .multilineTextAlignment(.center)
    .padding()
    .frame(maxWidth: .infinity)
  }
}

extension NativeUnavailableView where Heading == Label<Text, Image>, Detail == Text, Actions == EmptyView {
  init(_ title: LocalizedStringKey, systemImage: String, description: Text) {
    self.init { Label(title, systemImage: systemImage) } description: { description } actions: { EmptyView() }
  }

  @ViewBuilder
  static func search(text: String) -> some View {
    if #available(iOS 17.0, *) {
      ContentUnavailableView.search(text: text)
    } else {
      Self("没有匹配的远程实例", systemImage: "magnifyingglass", description: Text("未找到与“\(text)”匹配的名称或地址。"))
    }
  }
}

private struct NativeUnavailableLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(spacing: 10) {
      configuration.icon.font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
      configuration.title.accessibilityAddTraits(.isHeader)
    }
  }
}
