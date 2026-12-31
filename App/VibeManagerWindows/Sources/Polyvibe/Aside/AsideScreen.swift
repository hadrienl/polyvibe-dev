#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    typealias NativeAsideView = WinUIAsideView
  #else
    typealias NativeAsideView = GtkAsideView
  #endif

  /// The session's aside on Windows and Linux (#921): in a popover under its button, or in a window
  /// of its own above the application's. One for the window, made with the shell.
  @MainActor
  final class AsideScreen {
    let pane: AsidePane
    /// Its button in the title bar.
    var anchor: NativeElement?
    private var window: NativeWindow?
    private lazy var popover = NativePopover()
    private var closedAt = Date.distantPast
    private var shown: Shown?
    /// The size its window was left at, while the application runs.
    private var windowSize: (width: Double, height: Double)?
    /// The messages, written into the native view of a conversation.
    private lazy var reader: ConversationReader = {
      let reader = ConversationReader()
      reader.openURL = { ConversationScreen.open($0) }
      reader.reveal = { NativeHooks.reveal(path: $0) }
      return reader
    }()
    #if os(Linux)
      /// GTK's view connects for the life of the process: one, moved from an opening to the next.
      private lazy var native = makeConversation()
    #endif

    /// The aside on screen.
    private struct Shown {
      let opening: AsidePane.Opening
      let editing: AsideEditing
      let view: NativeAsideView
      let window: NativeNotesWindow?
      let contents: InspectorWatch<AsideEditing.Contents>
      let draft: InspectorWatch<String>
      let focus: InspectorWatch<Int>
      let themes: InspectorWatch<DesktopConversationThemes>
    }

    init(model: AppModel) { pane = AsidePane(model: model) }

    func start(in window: NativeWindow) {
      self.window = window
      pane.onOpeningChanged { [weak self] in self?.show() }
      pane.onLeaveWindow { [weak window] in window?.takeKeyboard() }
      pane.onFocusWindow { [weak self] in self?.shown?.window?.takeKeyboard() }
      pane.ignoresPress { [weak self] in
        self.map { Date().timeIntervalSince($0.closedAt) < 0.3 } ?? false
      }
    }

    private func makeConversation() -> NativeConversationView {
      let native = NativeConversationView()
      native.setName(AsidePane.title)
      #if os(Linux)
        native.sideMargin = 14
      #endif
      native.perform = { [weak reader] in reader?.perform($0) }
      native.reachedTop = { [weak reader] in reader?.showEarlier() }
      native.reachedEnd = { [weak reader] in reader?.showLater() }
      return native
    }

    private func show() {
      let opening = pane.opening
      guard opening != shown?.opening else { return }
      // Its window follows the selection: the same one, where the user put it.
      let kept = opening?.isDetached == true ? shown?.window : nil
      putAway(keepingWindow: kept != nil)
      guard let opening else { return }
      let editing = pane.editing(for: opening)
      #if os(Windows)
        // Empty: the reader writes what changes from what it wrote in the view before.
        reader.view = nil
        reader.show(nil)
        let native = makeConversation()
      #endif
      reader.view = native
      reader.show(
        editing.messages,
        workingDirectory: pane.model.session(withID: opening.sessionID).flatMap {
          RestartSession.workingDirectoryPath(of: $0)
        })
      let view = NativeAsideView(
        editing: editing, conversation: native, isDetached: opening.isDetached,
        move: { [pane] in opening.isDetached ? pane.attach() : pane.detach() },
        leave: { [pane] in pane.leave() })
      var detached: NativeNotesWindow?
      if opening.isDetached {
        let made = kept ?? NativeNotesWindow(size: windowSize ?? pane.size, above: window)
        made.onClosed = { [pane] in pane.windowClosed(opening) }
        made.onActive = { [pane] in pane.windowIsActive($0) }
        // Kept for another session, it is not said again to have the keyboard.
        if made.isActive { pane.windowIsActive(true) }
        detached = made
      }
      let workspace = pane.model.conversations
      var asked = editing.focusRequest
      shown = Shown(
        opening: opening, editing: editing, view: view, window: detached,
        contents: InspectorWatch({ editing.contents }) { contents in
          view.show(contents)
          detached?.setTitle(contents.title)
        },
        // The session closed, or its aside erased, empties it.
        draft: InspectorWatch({ editing.draft }) { _ in view.followDraft() },
        focus: InspectorWatch({ editing.focusRequest }) {
          if $0 > asked { view.focus() }
          asked = $0
        },
        themes: InspectorWatch({
          DesktopConversationThemes(workspace: workspace, session: editing.themeName)
        }) { view.applyThemes($0) })
      if let detached {
        #if os(Linux)
          detached.show(tools: view.tools)
        #endif
        detached.open(view.element, takesKeyboard: opening.takesKeyboard)
      } else if let anchor {
        view.setSize(pane.size)
        popover.onClosed = { [weak self, pane] in
          self?.closedAt = Date()
          pane.popoverClosed(opening)
        }
        popover.open(view.element, at: PopoverAnchor(element: anchor))
      } else {
        pane.popoverClosed(opening)
        return
      }
      if opening.takesKeyboard { view.focus() }
    }

    private func putAway(keepingWindow: Bool = false) {
      guard let shown else { return }
      self.shown = nil
      shown.contents.cancel()
      shown.draft.cancel()
      shown.focus.cancel()
      shown.themes.cancel()
      shown.view.end()
      shown.editing.end()
      if let window = shown.window {
        guard !keepingWindow else { return }
        windowSize = window.size ?? windowSize
        window.close()
      } else {
        popover.onClosed = nil
        popover.close()
        closedAt = Date()
      }
    }

    // MARK: - The interface proof

    /// One of its own buttons.
    func pressForProof(_ button: String) {
      switch button {
      case "detach": pane.detach()
      case "attach": pane.attach()
      case "erase": shown?.editing.erase()
      default: break
      }
    }

    /// What the aside on screen says, by the names of the proof's report.
    var report: [String: Any] {
      guard let shown else { return ["open": false] }
      let contents = shown.editing.contents
      return [
        "open": true, "detached": shown.opening.isDetached,
        "title": contents.title, "quote": contents.quote?.excerpt ?? "",
        "answering": contents.isAnswering, "failure": contents.failure ?? "",
        "field": shown.view.fieldForProof, "hasKeyboard": shown.view.hasKeyboardForProof,
        "blocksDrawn": shown.view.blocksForProof,
        "messages": reader.shown.map { block in
          block.paragraphs.map { $0.spans.map(\.text).joined() }.joined(separator: "\n")
        },
      ]
    }
  }
#endif
