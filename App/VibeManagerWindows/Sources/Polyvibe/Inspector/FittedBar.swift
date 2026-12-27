#if os(Linux) || os(Windows)
  @_spi(Backends) import SwiftCrossUI
  import VibePresentation

  /// The step the bar under the session is drawn at, kept from what it was measured to take.
  @MainActor
  final class BarFitting: SwiftCrossUI.ObservableObject {
    nonisolated(unsafe) let didChange = SwiftCrossUI.Publisher()
    /// Drawn again when the step changes, and only then.
    private var drawings = 0 { didSet { didChange.send() } }
    private var fit = StatusBarFit()
    private var isDrawingAgain = false
    /// How the bar was last drawn: read by the proof.
    private(set) var drawn = (step: -1, needed: 0.0, offered: 0.0)

    func density(of shape: String) -> StatusBarFit.Density {
      _ = drawings
      return fit.density(of: shape)
    }

    func claimed(
      _ needed: Double, offered width: Double, of shape: String, at density: StatusBarFit.Density
    ) -> Double {
      fit.claimed(needed, offered: width, of: shape, at: density)
    }

    func drew(_ shape: String, at density: StatusBarFit.Density, width: Double, available: Double) {
      drawn = (density.rawValue, width, available)
      fit.note(width: width, of: shape, at: density, available: available)
      guard fit.density(of: shape) != density, !isDrawingAgain else { return }
      isDrawingAgain = true
      // Not while SwiftCrossUI lays the window out.
      Task { @MainActor in
        isDrawingAgain = false
        drawings += 1
      }
    }
  }

  /// SwiftCrossUI has no `ViewThatFits`: this measures its content with all the room it wants, each
  /// time it is laid out, and has `BarFitting` choose the next drawing from it.
  struct FittedBar<Content: View>: View {
    let fitting: BarFitting
    let shape: String
    let density: StatusBarFit.Density
    let content: Content
    private let measure = Measure()

    /// What the last layout found, for its commit.
    @MainActor
    private final class Measure {
      var width: Double?
      var available: Double?
    }

    init(
      fitting: BarFitting, shape: String, density: StatusBarFit.Density,
      @ViewBuilder content: () -> Content
    ) {
      self.fitting = fitting
      self.shape = shape
      self.density = density
      self.content = content()
    }

    var body: Content { return content }

    func computeLayout<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
      environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
      func layout(_ size: ProposedViewSize) -> ViewLayoutResult {
        defaultComputeLayout(
          widget, children: children, proposedSize: size, environment: environment,
          backend: backend)
      }
      guard let offered = proposedSize.width, offered.isFinite else { return layout(proposedSize) }
      if offered > 0 {
        measure.width = layout(ProposedViewSize(nil, proposedSize.height)).size.width
        measure.available = offered
      }
      // Last: what is committed is the layout computed last.
      var result = layout(proposedSize)
      result.size.width = fitting.claimed(
        result.size.width, offered: offered, of: shape, at: density)
      return result
    }

    func commit<Backend: BaseAppBackend>(
      _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
      environment: EnvironmentValues, backend: Backend
    ) {
      defaultCommit(
        widget, children: children, layout: layout, environment: environment, backend: backend)
      if let width = measure.width, let available = measure.available {
        fitting.drew(shape, at: density, width: width, available: available)
      }
    }
  }
#endif
