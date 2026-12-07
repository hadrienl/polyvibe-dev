import CompanionCore
import SwiftUI

/// Back to the end of the conversation, centred over the composer while the reader is above (#699),
/// as on the Mac (#619).
///
/// An arrow alone while nothing arrived; the same button grows into « 3 new messages » once
/// something did, rather than a second one appearing elsewhere.
struct JumpToBottomButton: View {
  let state: ConversationScrollState.JumpToBottom
  let action: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if state != .hidden {
        button
          .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state)
  }

  private var button: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.down")
        if case .newMessages(let count) = state {
          Text("\(count) new messages").lineLimit(1).fixedSize()
        }
      }
      .font(.footnote.weight(.semibold))
      .padding(.horizontal, state == .arrow ? 0 : 14)
      // The arrow alone is a circle as tall as the pill with words, and as a finger needs.
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(Capsule())
      .glassEffect(.regular.interactive(), in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
  }

  private var name: Text {
    if case .newMessages(let count) = state { return Text("\(count) new messages") }
    return Text(
      "Scroll to Bottom",
      comment:
        "Over the conversation, once the reader has scrolled up: goes back to its end (#699).")
  }
}

/// Where the end of the conversation is, as a jump to it aims: below the last entry's margin.
enum ConversationEnd: Hashable {
  case id
}

/// What the conversation's scroll view says of its position, for following its end (#699).
struct ScrollReading: Equatable {
  /// How far the content is scrolled, from its top.
  let offset: Double
  /// How much content lies below what is visible over the composer.
  let distanceToBottom: Double

  init(_ geometry: ScrollGeometry) {
    offset = geometry.contentOffset.y
    // The container is the size left between the insets (the bars, the composer): the content
    // is at its end when its offset is its height less the top inset and that size.
    distanceToBottom =
      geometry.contentSize.height - geometry.contentInsets.top - geometry.containerSize.height
      - geometry.contentOffset.y
  }
}
