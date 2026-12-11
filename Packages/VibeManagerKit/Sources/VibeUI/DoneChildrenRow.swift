import SwiftUI
import VibeDomain

/// “Show Done Sessions (3)” under a coordinator's children, or “Hide Done Sessions” once shown.
struct DoneChildrenRow: View {
  let done: CoordinatorDoneChildren
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 6) {
        // Turned rather than swapped, as the coordinator's: a new symbol would only fade in.
        Image(systemName: "chevron.down")
          .font(.caption2.weight(.semibold))
          .rotationEffect(.degrees(done.isShown ? 180 : 0))
        if done.isShown {
          Text("Hide Done Sessions", bundle: .module)
        } else {
          Text("Show Done Sessions (\(done.count))", bundle: .module)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.leading, SessionRow.childIndent)
    .padding(.vertical, 2)
    .accessibilityIdentifier("coordinator-done-children")
  }
}
