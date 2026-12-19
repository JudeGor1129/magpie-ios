import SwiftUI

/// Keeps the same navigation destinations and toolbar actions on iOS 15.
struct MagpieNavigation<Content: View>: View {
  private let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    if #available(iOS 16.0, *) {
      NavigationStack { content }
    } else {
      NavigationView { content }
        .navigationViewStyle(.stack)
    }
  }
}

struct MagpieLabeledRow<Title: View, Value: View>: View {
  @Environment(\.dynamicTypeSize) private var textSize
  private let title: Title
  private let value: Value

  init(@ViewBuilder content: () -> Value, @ViewBuilder label: () -> Title) {
    value = content()
    title = label()
  }

  var body: some View {
    if #available(iOS 16.0, *) {
      LabeledContent { value } label: { title }
    } else {
      Group {
        if textSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: 4) {
            title
            value.foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          HStack(alignment: .firstTextBaseline) {
            title.layoutPriority(1)
            Spacer(minLength: 12)
            value.foregroundStyle(.secondary).multilineTextAlignment(.trailing)
          }
        }
      }
      .accessibilityElement(children: .combine)
    }
  }
}

extension MagpieLabeledRow where Title == Text, Value == Text {
  init(_ title: LocalizedStringKey, value: String) {
    self.init { Text(verbatim: value) } label: { Text(title) }
  }
}

extension View {
  @ViewBuilder
  func magpieListBackgroundHidden() -> some View {
    if #available(iOS 16.0, *) {
      scrollContentBackground(.hidden)
    } else {
      // iOS 15 lists/forms retain their adaptive system background.
      self
    }
  }
}
