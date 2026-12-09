@_spi(Backends) import SwiftCrossUI

/// Keeps its content's layouts from one update to the next while the content is the same.
///
/// SwiftCrossUI forgets every layout at each commit (`ViewGraphNode.commit` empties its cache), so
/// each step of a window resize lays out every row again, though a scroll view proposes its content
/// the same size whatever the window's: its own width, any height. With 500 sessions that was most
/// of a step (#491). Here the content's layouts are kept by proposal, and its commit skipped, until
/// `version` changes, the colour scheme changes, or something inside changes size (seen through the
/// `onResize` the content is given). SwiftCrossUI's public `View` requirements only; `onResize` is
/// its `Backends` SPI.
///
/// What a kept layout does not see: a new value of the content with the same `version`, and every
/// environment value but the colour scheme (font, window scale…). A skipped commit also skips what
/// the content's commit applies from the environment (enabled state, focus, a list's selection
/// set from code). So `version` must cover every
/// input of the rows — the proof's are fixed but for the ids and counts it gives — and rows must
/// have no state of their own that changes them without changing their size.
struct LayoutMemo<Content: View>: View {
  /// What the content shows, for whatever can change it from above: a new value lays it out again.
  let version: AnyHashable
  let content: Content

  init(version: AnyHashable, @ViewBuilder content: () -> Content) {
    self.version = version
    self.content = content()
  }

  var body: Content {
    return content  // `return`: not through the view builder, which would wrap it.
  }

  func children<Backend: BaseAppBackend>(
    backend: Backend,
    snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
    environment: EnvironmentValues
  ) -> any ViewGraphNodeChildren {
    LayoutMemoChildren(
      inner: defaultChildren(backend: backend, snapshots: snapshots, environment: environment))
  }

  func layoutableChildren<Backend: BaseAppBackend>(
    backend: Backend,
    children: any ViewGraphNodeChildren
  ) -> [LayoutSystem.LayoutableChild] {
    defaultLayoutableChildren(backend: backend, children: Self.memo(children).inner)
  }

  func asWidget<Backend: BaseAppBackend>(
    _ children: any ViewGraphNodeChildren,
    backend: Backend
  ) -> Backend.Widget {
    defaultAsWidget(Self.memo(children).inner, backend: backend)
  }

  func computeLayout<Backend: BaseAppBackend>(
    _ widget: Backend.Widget,
    children: any ViewGraphNodeChildren,
    proposedSize: ProposedViewSize,
    environment: EnvironmentValues,
    backend: Backend
  ) -> ViewLayoutResult {
    let memo = Self.memo(children)
    guard ProofContent.layoutMemo else {
      return defaultComputeLayout(
        widget, children: memo.inner, proposedSize: proposedSize, environment: environment,
        backend: backend)
    }
    memo.forgetUnless(version: version, colorScheme: environment.colorScheme)
    memo.asked = proposedSize
    memo.askedEnvironment = environment
    if let kept = memo.layouts[proposedSize] {
      memo.laidOutForLastAsk = false
      return kept
    }
    return memo.layOut(proposedSize) { proposal, environment in
      defaultComputeLayout(
        widget, children: memo.inner, proposedSize: proposal, environment: environment,
        backend: backend)
    }
  }

  func commit<Backend: BaseAppBackend>(
    _ widget: Backend.Widget,
    children: any ViewGraphNodeChildren,
    layout: ViewLayoutResult,
    environment: EnvironmentValues,
    backend: Backend
  ) {
    let memo = Self.memo(children)
    guard ProofContent.layoutMemo, let asked = memo.asked else {
      defaultCommit(
        widget, children: memo.inner, layout: layout, environment: environment, backend: backend)
      return
    }
    var layout = layout
    if memo.laidOutSinceCommit && !memo.laidOutForLastAsk || memo.contentProposal != asked {
      // The content was laid out during this update, but not by the last layout asked, the one
      // committed: by a probe, perhaps for another proposal, in an environment SwiftCrossUI
      // allows to cache. Lay it out for the one committed, so that its nodes, and their own later
      // updates, start from there.
      layout = memo.layOut(asked) { proposal, environment in
        defaultComputeLayout(
          widget, children: memo.inner, proposedSize: proposal, environment: environment,
          backend: backend)
      }
    } else if !memo.laidOutSinceCommit, memo.committedProposal == asked {
      // Nothing laid out since the last commit, which was for this proposal: the widgets are
      // already where this commit would put them.
      ProofRun.memoCommitsSkipped += 1
      return
    }
    defaultCommit(
      widget, children: memo.inner, layout: layout, environment: environment, backend: backend)
    memo.committedProposal = asked
    memo.laidOutSinceCommit = false
  }

  private static func memo(_ children: any ViewGraphNodeChildren) -> LayoutMemoChildren {
    guard let memo = children as? LayoutMemoChildren else {
      fatalError("LayoutMemo given children it did not make: \(type(of: children))")
    }
    return memo
  }
}

/// The content's own children, and what is kept of its layouts. One per `LayoutMemo` node: the
/// node keeps its children for its whole life.
@MainActor
final class LayoutMemoChildren: ViewGraphNodeChildren {
  let inner: any ViewGraphNodeChildren
  var layouts: [ProposedViewSize: ViewLayoutResult] = [:]
  private var proposals: [ProposedViewSize] = []
  /// The proposal the content's nodes were last laid out for, and the one last committed.
  var contentProposal: ProposedViewSize?
  var committedProposal: ProposedViewSize?
  var laidOutSinceCommit = true
  /// Whether the last layout asked laid the content out, rather than gave back a kept one.
  var laidOutForLastAsk = false
  /// The proposal of the last layout asked, which a commit follows, and the environment it came in.
  var asked: ProposedViewSize?
  var askedEnvironment: EnvironmentValues?
  private var version: AnyHashable?
  private var colorScheme: ColorScheme?

  init(inner: any ViewGraphNodeChildren) {
    self.inner = inner
  }

  var widgets: [AnyWidget] { inner.widgets }
  var erasedNodes: [ErasedViewGraphNode] { inner.erasedNodes }

  func forgetUnless(version: AnyHashable, colorScheme: ColorScheme) {
    if version != self.version || colorScheme != self.colorScheme {
      forget()
      self.version = version
      self.colorScheme = colorScheme
    }
  }

  /// Lays the content out for `proposal`, telling this memo when something inside changes size.
  func layOut(
    _ proposal: ProposedViewSize,
    _ compute: (ProposedViewSize, EnvironmentValues) -> ViewLayoutResult
  ) -> ViewLayoutResult {
    guard let environment = askedEnvironment else {
      fatalError("LayoutMemo laid out before it was asked to")
    }
    let forward = environment.onResize
    let result = compute(
      proposal,
      environment.with(\.onResize) { [weak self] size in
        self?.forget()
        forward(size)
      })
    ProofRun.memoLayouts += 1
    // The last few proposals only: a long drag would keep one tree per width otherwise. Four were
    // too few on WinUI, whose scroll bar has a width: each was thrown away before it was asked again.
    proposals.removeAll { $0 == proposal }
    proposals.append(proposal)
    if proposals.count > 8 { layouts[proposals.removeFirst()] = nil }
    layouts[proposal] = result
    contentProposal = proposal
    laidOutForLastAsk = true
    laidOutSinceCommit = true
    return result
  }

  func forget() {
    layouts = [:]
    proposals = []
    laidOutSinceCommit = true
  }
}
