#if os(Linux) || os(Windows)
  import SwiftCrossUI

  /// A part of a window that takes all the room it is given, and answers the stacks around it without
  /// laying its content out (#924).
  ///
  /// Before it gives a child its size, a SwiftCrossUI stack asks what the child would take of no
  /// room and of an infinite one, and each stack inside that child asks its own in turn: for each
  /// step of a resize, the session's part was laid out ten times, once of which was drawn. What
  /// fills its room is known beforehand: all of an infinite room, and its least size of none. That
  /// least size is measured for each update of the window, not kept from one to the next.
  struct Filling<Inner: View>: View {
    private let isMeasured: Bool
    private let content: () -> Inner

    /// - Parameter isMeasured: `false` for a content that asks for no room at all, such as a
    ///   `GeometryReader`, which is never laid out to learn it.
    init(isMeasured: Bool = true, @ViewBuilder _ content: @escaping () -> Inner) {
      self.isMeasured = isMeasured
      self.content = content
    }

    var body: EmptyView {
      return EmptyView()  // `return`: not through the view builder, which would wrap it.
    }

    func children<Backend: BaseAppBackend>(
      backend _: Backend, snapshots _: [ViewGraphSnapshotter.NodeSnapshot]?,
      environment _: EnvironmentValues
    ) -> any ViewGraphNodeChildren {
      FillingChildren<Inner>()
    }

    func layoutableChildren<Backend: BaseAppBackend>(
      backend _: Backend, children _: any ViewGraphNodeChildren
    ) -> [LayoutSystem.LayoutableChild] {
      []
    }

    func asWidget<Backend: BaseAppBackend>(
      _: any ViewGraphNodeChildren, backend: Backend
    ) -> Backend.Widget {
      backend.createContainer()
    }

    func computeLayout<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren,
      proposedSize: ProposedViewSize, environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
      let state = Self.state(children)
      if let answer = answer(to: proposedSize, state) {
        state.isAnswered = true
        return answer
      }
      return layOut(widget, state, proposedSize, environment, backend)
    }

    func commit<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
      environment: EnvironmentValues, backend: Backend
    ) {
      let state = Self.state(children)
      // Drawn at a size that was only asked about: laid out for good first.
      let isDrawable = layout.size.width.isFinite && layout.size.height.isFinite
      if state.isAnswered, isDrawable {
        _ = layOut(widget, state, ProposedViewSize(layout.size), environment, backend)
      }
      state.leastSizes = [:]
      guard isDrawable, let node = state.node else { return }
      _ = node.commit()
      backend.setPosition(ofChildAt: 0, in: widget, to: .zero)
      backend.setSize(
        of: widget,
        to: SIMD2(Int(layout.size.width.rounded(.up)), Int(layout.size.height.rounded(.up))))
    }

    private static func state(_ children: any ViewGraphNodeChildren) -> FillingChildren<Inner> {
      guard let state = children as? FillingChildren<Inner> else {
        preconditionFailure("The children of another view")
      }
      return state
    }

    /// What is known of the size without laying the content out; `nil` when it has to be.
    private func answer(
      to proposal: ProposedViewSize, _ state: FillingChildren<Inner>
    ) -> ViewLayoutResult? {
      guard isMeasured else {
        return FillingSize.known(for: proposal, least: .zero).map {
          ViewLayoutResult(size: $0, childResults: [])
        }
      }
      // Of no room at all: this is what measures it.
      guard proposal != .zero, let width = proposal.width,
        let least = state.leastSizes[width] ?? state.leastSizes[0],
        let size = FillingSize.known(for: proposal, least: least.size)
      else { return nil }
      return least.with(\.size, size)
    }

    private func layOut<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, _ state: FillingChildren<Inner>, _ proposal: ProposedViewSize,
      _ environment: EnvironmentValues, _ backend: Backend
    ) -> ViewLayoutResult {
      let view = content()
      let node: AnyViewGraphNode<Inner>
      if let made = state.node {
        node = made
      } else {
        node = AnyViewGraphNode(for: view, backend: backend, environment: environment)
        state.node = node
        backend.insert(node.widget.into(), into: widget, at: 0)
      }
      let result = node.computeLayout(
        with: view, proposedSize: proposal, environment: environment)
      state.isAnswered = false
      let answer = ViewLayoutResult(
        size: result.size, childResults: [result],
        participateInStackLayoutsWhenEmpty: result.participateInStackLayoutsWhenEmpty)
      if let width = proposal.width, proposal.height == 0 { state.leastSizes[width] = answer }
      return answer
    }
  }

  enum FillingSize {
    /// The size of what fills its room, for the rooms a stack only asks about: none or an infinite
    /// one, in either direction. `nil` for any other, which may be the one drawn.
    static func known(for proposal: ProposedViewSize, least: ViewSize) -> ViewSize? {
      guard let width = proposal.width, let height = proposal.height,
        [width, height].contains(where: { $0 == 0 || $0 == .infinity })
      else { return nil }
      return ViewSize(max(width, least.width), max(height, least.height))
    }
  }

  @MainActor
  private final class FillingChildren<Inner: View>: ViewGraphNodeChildren {
    var node: AnyViewGraphNode<Inner>?
    /// What the content takes of no height, by the width it was offered, until the next commit.
    var leastSizes: [Double: ViewLayoutResult] = [:]
    /// Whether the last size asked was answered without the content.
    var isAnswered = false

    var widgets: [AnyWidget] { node.map { [$0.widget] } ?? [] }
    var erasedNodes: [ErasedViewGraphNode] {
      node.map { [ErasedViewGraphNode(wrapping: $0)] } ?? []
    }
  }
#endif
