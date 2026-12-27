#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeDesktopComposition

  /// The session and its web view (#506): side by side, or in turn where the window is too narrow
  /// for both, with the Mac's choice between them (#69).
  ///
  /// The session's view keeps its place whatever the web view does: its conversation is a native
  /// view, which cannot be made again. In turn, the web view is laid over it.
  /// The drawer of side terminals is under both, out of this view (#504).
  struct WebArrangementView<Session: View>: View {
    let panel: WebPanel
    let height: Double
    let session: Session
    @State var arrangement: ModelMirror<WebPanelArrangement>

    init(panel: WebPanel, height: Double, @ViewBuilder session: () -> Session) {
      self.panel = panel
      self.height = height
      self.session = session()
      _arrangement = State(wrappedValue: panel.arrangement)
    }

    private var isCovered: Bool { arrangement.value == .inTurn(showsWeb: true) }

    var body: some View {
      VStack(spacing: 0) {
        if case .inTurn(let showsWeb) = arrangement.value {
          WebTurnChoice(panel: panel, showsWeb: showsWeb)
          Hairline()
        }
        ZStack(alignment: .topLeading) {
          WebRoomReporter(panel: panel)
          HStack(spacing: 0) {
            session.disabled(isCovered).opacity(isCovered ? 0 : 1)
            if arrangement.value == .beside {
              WebPanelView(panel: panel, fills: false, height: height)
            }
          }
          if isCovered {
            // Takes the clicks beside the panel's controls, which would reach the session under it.
            Color.black.opacity(0)
            WebPanelView(panel: panel, fills: true, height: height)
          }
        }
      }
    }
  }

  /// “Session”, not “Conversation” or “Terminal”: as on the Mac, those are the session's own views.
  private struct WebTurnChoice: View {
    let panel: WebPanel
    let showsWeb: Bool

    var body: some View {
      HStack(spacing: 0) {
        #if os(Linux)
          // GNOME centres the choice of a view.
          Spacer()
        #endif
        SegmentedChoice(
          [DesktopWebPanel.label(.session), DesktopWebPanel.label(.web)],
          selected: showsWeb ? 1 : 0, name: DesktopWebPanel.label(.mainView)
        ) { [panel] in panel.desktop.show(web: $0 == 1) }
        Spacer()
      }
      .padding(6)
      .onAppear { panel.isChoiceShown = true }
      .onDisappear { panel.isChoiceShown = false }
    }
  }
#endif
