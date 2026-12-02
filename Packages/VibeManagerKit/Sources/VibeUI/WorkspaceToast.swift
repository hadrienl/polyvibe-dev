import SwiftUI

/// A workspace notice floats above the session without taking space from its terminal.
/// Errors stay until the model resolves them or the user explicitly puts them aside.
struct WorkspaceToast<Content: View, Actions: View>: View {
  let dismiss: (() -> Void)?
  @ViewBuilder let content: () -> Content
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 10) {
        content()
        Spacer(minLength: 0)
        if let dismiss {
          Button(action: dismiss) {
            Image(systemName: "xmark")
              .frame(width: 20, height: 20)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .accessibilityLabel(Text("Dismiss", bundle: .module))
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      ToastActionsLayout(spacing: 8) {
        actions()
      }
      .controlSize(.small)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.background, in: RoundedRectangle(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12)
        .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        .allowsHitTesting(false)
    }
    .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
    .accessibilityElement(children: .contain)
  }
}

/// Actions keep their natural size and wrap when the detail column is narrow or text is large.
struct ToastActionsLayout: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let arrangement = arrange(subviews, width: bounds.width)
    for (index, point) in arrangement.origins.enumerated() {
      let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
      subviews[index].place(
        at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
        proposal: ProposedViewSize(size))
    }
  }

  private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
    var origins: [CGPoint] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var usedWidth: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if x > 0, x + size.width > width {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      origins.append(CGPoint(x: x, y: y))
      usedWidth = max(usedWidth, x + size.width)
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return (CGSize(width: usedWidth, height: y + rowHeight), origins)
  }
}

/// Only the cards intercept clicks. The empty overlay leaves the terminal and composer usable.
/// The stack's content is measured independently of its viewport, so large reports scroll
/// rather than pushing the bottommost card or its actions outside the window.
struct WorkspaceToastStack<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var contentHeight: CGFloat?

  var body: some View {
    GeometryReader { geometry in
      let maximumHeight = max(0, geometry.size.height - 32) * 0.7
      ScrollView {
        VStack(alignment: .trailing, spacing: 10) {
          content()
        }
        .padding(8)
        .onGeometryChange(for: CGFloat.self) { proxy in
          proxy.size.height
        } action: { height in
          contentHeight = height
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .defaultScrollAnchor(.bottom)
      .frame(width: min(456, max(0, geometry.size.width - 16)))
      .frame(height: min(contentHeight ?? maximumHeight, maximumHeight))
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
      .accessibilityIdentifier("workspace-notifications")
    }
  }
}
