#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeDesktopComposition
  import VibePresentation

  #if os(Windows)
    import WinSDK
    import WinUI
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  /// What #497 adds to the window, held for `Shell`: the draft and what else takes the session's
  /// place, the requests of the agents, in the palette and in the floating panel.
  @MainActor
  final class CreationShell {
    /// The commands whose parts are here.
    static let surfaces: DesktopSurfaces = [.newSession, .quickOpen, .requests, .agentSwitch]

    let screen: CreationScreen
    let requests: RequestPalettePresentation
    let palette: ModelMirror<RequestPaletteSnapshot>
    /// The request of the session on screen, for its conversation (#886).
    let conversationCard: ModelMirror<RequestCardForm?>
    let failure: ModelMirror<FailureNotice?>
    private let floatingPanel: FloatingPanelController
    private var outcomeWatch: ModelWatch<Foundation.UUID?>?

    init(model: AppModel) {
      screen = CreationScreen(model: model)
      let requests = RequestPalettePresentation(model: model)
      self.requests = requests
      floatingPanel = FloatingPanelController(requests: requests)
      palette = ModelMirror { RequestPaletteSnapshot(requests) }
      conversationCard = ModelMirror { requests.conversationCard }
      failure = ModelMirror { FailureNotice(model) }
    }

    func start(in window: NativeWindow) {
      screen.start(in: window)
      floatingPanel.start(above: window)
      screen.model.activateApplication = { [weak window] in
        guard let window else { return }
        #if os(Windows)
          try? window.activate()
          if let handle = window.getHWND() {
            if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
            SetForegroundWindow(handle)
          }
        #else
          window.takeKeyboard()
        #endif
      }
      // What an answer did is said for a moment, in the palette or in the floating panel.
      outcomeWatch = ModelWatch({ [requests] in requests.outcome?.id }) { [requests] _ in
        guard let outcome = requests.outcome else { return }
        NativeHooks.afterDelay(seconds: outcome.seconds) {
          requests.model.dismissRequestOutcome(outcome.id)
        }
      }
      // The ages of the requests follow the clock.
      NativeHooks.every(milliseconds: 30_000) { [requests] in
        requests.refresh()
        return true
      }
    }

    /// Once the sessions are loaded.
    func runProof(_ environment: DesktopEnvironment) {
      CreationProof.run(
        on: screen, requests: requests, panel: floatingPanel, launcher: environment.launcher)
    }
  }

  /// The session's detail, `content`, and over it what takes its place. It is kept in the window
  /// under a draft, and hidden: its native views are made once.
  struct CreationStage<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let shell: CreationShell
    private let content: Content
    @SwiftCrossUI.State private var covered: ModelMirror<Bool>
    @SwiftCrossUI.State private var showsQuickOpen: ModelMirror<Bool>
    @SwiftCrossUI.State private var failure: ModelMirror<FailureNotice?>

    init(_ shell: CreationShell, @ViewBuilder content: () -> Content) {
      self.shell = shell
      self.content = content()
      _covered = State(wrappedValue: shell.screen.covered)
      _showsQuickOpen = State(wrappedValue: shell.screen.showsQuickOpen)
      _failure = State(wrappedValue: shell.failure)
    }

    var body: some SwiftCrossUI.View {
      let isCovered = covered.value
      ZStack {
        VStack(spacing: 0) {
          if let notice = failure.value {
            FailureView(notice: notice, model: shell.screen.model)
          }
          content
        }
        .inspect(.afterUpdate) {
          #if os(Windows)
            // The field that had the keyboard goes with what covered the session. WinUI would give it
            // to a button of the menu's row, whose tooltip then opens (#881).
            if !isCovered, $0.visibility == .collapsed {
              NativeInput.focus(Shell.shared.nativeSidebarList().list)
            }
          #endif
          NativeInput.setShown(!isCovered, $0)
        }
        if isCovered { MainStageView(screen: shell.screen) }
        if showsQuickOpen.value { QuickOpenView(screen: shell.screen) }
      }
    }
  }
#endif
