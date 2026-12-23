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
    let session: Session
    @State var arrangement: ModelMirror<WebPanelArrangement>

    init(panel: WebPanel, @ViewBuilder session: () -> Session) {
      self.panel = panel
      self.session = session()
      _arrangement = State(wrappedValue: panel.arrangement)
    }

    private var isCovered: Bool { arrangement.value == .inTurn(showsWeb: true) }

    var body: some View {
      VStack(spacing: 0) {
        if case .inTurn(let showsWeb) = arrangement.value {
          WebTurnChoice(panel: panel, showsWeb: showsWeb)
          Divider()
        }
        ZStack(alignment: .topLeading) {
          WebRoomReporter(panel: panel)
          HStack(spacing: 0) {
            session.disabled(isCovered).opacity(isCovered ? 0 : 1)
            if arrangement.value == .beside { WebPanelView(panel: panel, fills: false) }
          }
          if isCovered {
            // Takes the clicks beside the panel's controls, which would reach the session under it.
            Color.black.opacity(0)
            WebPanelView(panel: panel, fills: true)
          }
        }
      }
    }
  }

  /// “Session”, not “Conversation” or “Terminal”: as on the Mac, those are the session's own views.
  private struct WebTurnChoice: View {
    let panel: WebPanel
    let showsWeb: Bool
    /// Changed to draw the choice again: when a click turned the selected one off, and after each
    /// change — on Windows, SwiftCrossUI colours a button's label from the state it is leaving, and
    /// the one just turned off was white on white.
    @State var generation = 0

    var body: some View {
      HStack(spacing: 2) {
        Toggle(DesktopWebPanel.label(.session), isOn: binding(web: false)).toggleStyle(.button)
        Toggle(DesktopWebPanel.label(.web), isOn: binding(web: true)).toggleStyle(.button)
        Spacer()
      }
      .help(DesktopWebPanel.label(.mainView))
      .padding(6)
      .onAppear { panel.isChoiceShown = true }
      .onDisappear { panel.isChoiceShown = false }
      .onChange(of: showsWeb, initial: true) {
        // Once this pass has put the buttons in their state.
        Task { @MainActor in generation += 1 }
      }
    }

    private func binding(web: Bool) -> Binding<Bool> {
      Binding(
        get: { showsWeb == web },
        set: { isOn in
          if isOn { panel.desktop.show(web: web) } else { generation += 1 }
        })
    }
  }
#endif
