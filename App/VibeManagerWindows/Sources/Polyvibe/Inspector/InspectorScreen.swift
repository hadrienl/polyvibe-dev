#if os(Linux) || os(Windows)
  import Foundation
  import Observation
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinUI
    typealias NativeElement = WinUI.FrameworkElement
    typealias NativePopover = WinUIPopover
    typealias NativeLinesView = WinUILinesView
    typealias NativeNotesView = WinUINotesView
    typealias NativeNotesWindow = WinUINotesWindow
  #else
    import Gtk
    typealias NativeElement = Gtk.Widget
    typealias NativePopover = GtkInspectorPopover
    typealias NativeLinesView = GtkLinesView
    typealias NativeNotesView = GtkNotesView
    typealias NativeNotesWindow = GtkNotesWindow
  #endif

  /// Where a popover points: a widget, or a part of it.
  struct PopoverAnchor {
    var element: NativeElement
    /// In the widget's coordinates; the whole widget otherwise.
    var area: (x: Double, y: Double, width: Double, height: Double)?
  }

  /// Follows a value of the application's models under Swift's observation, until cancelled: what
  /// `ModelMirror` does for a SwiftCrossUI view, for a native one.
  @MainActor
  final class InspectorWatch<Value: Equatable> {
    private let read: @MainActor () -> Value
    private let changed: @MainActor (Value) -> Void
    private var last: Value?
    private var isCancelled = false
    /// Which tracking is current: one is made at each reading, and an older one that fires is let
    /// go.
    private var generation = 0

    init(
      _ read: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void
    ) {
      self.read = read
      self.changed = changed
      refresh()
    }

    /// Reads again now, for what changes with the time alone: how old a quota is.
    func refresh() {
      guard !isCancelled else { return }
      generation += 1
      let current = generation
      let value = Observation.withObservationTracking {
        read()
      } onChange: { [weak self] in
        // Called as the change begins: the new value is read once it is made.
        Task { @MainActor in
          guard let self, self.generation == current else { return }
          self.refresh()
        }
      }
      guard value != last else { return }
      last = value
      changed(value)
    }

    func cancel() { isCancelled = true }
  }

  /// Lines in a popover, followed while it is open: the session's usage, a folder's.
  @MainActor
  private final class LinesPopover {
    private let popover = NativePopover()
    private let lines: NativeLinesView
    private let read: @MainActor () -> [InspectorLine]
    private var watch: InspectorWatch<[InspectorLine]>?
    private var closed: (@MainActor () -> Void)?
    /// Which opening is on screen: a timer of an earlier one ends.
    private var opening = 0
    private var closedAt = Date.distantPast

    init(
      read: @escaping @MainActor () -> [InspectorLine],
      perform: @escaping @MainActor (InspectorCommand) -> Void
    ) {
      self.read = read
      lines = NativeLinesView(perform: perform)
      popover.onClosed = { [weak self] in self?.ended() }
    }

    var isOpen: Bool { watch != nil }
    /// Whether the popover closed on the click now being handled: its button does not open it
    /// again.
    var hasJustClosed: Bool { Date().timeIntervalSince(closedAt) < 0.3 }

    func open(at anchor: PopoverAnchor, closed: @escaping @MainActor () -> Void) {
      close()
      self.closed = closed
      watch = InspectorWatch(read) { [lines] in lines.show($0) }
      opening += 1
      let current = opening
      NativeHooks.every(milliseconds: 30_000) { [weak self] in
        guard let self, self.opening == current, let watch = self.watch else { return false }
        watch.refresh()
        return true
      }
      popover.open(lines.element, at: anchor)
    }

    func close() {
      guard isOpen else { return }
      popover.close()
      ended()
    }

    private func ended() {
      guard isOpen else { return }
      watch?.cancel()
      watch = nil
      closedAt = Date()
      let closed = closed
      self.closed = nil
      closed?()
    }
  }

  /// Keeps the bar as it is while one of its menus is open (#901). Drawing it again makes the menus
  /// again: an agent at work changes its figures several times a second, and the menu being read
  /// would lose its entries, and the submenu open in it.
  @MainActor @Observable
  final class BarMenus {
    enum Name: Hashable { case agent, effort }

    @ObservationIgnored private(set) var elements: [Name: NativeElement] = [:]
    @ObservationIgnored private var last: InspectorStatusBar?
    @ObservationIgnored private var isWaiting = false
    /// Counts the menus closed: the bar is read again then.
    private var closings = 0

    var isOpen: Bool { elements.values.contains { NativeLook.isMenuOpen(in: $0) } }

    func register(_ element: NativeElement, as name: Name) { elements[name] = element }

    func shown(_ bar: InspectorStatusBar?) -> InspectorStatusBar? {
      _ = closings
      // Another session's bar is never held back.
      guard let last, last.sessionID == bar?.sessionID, isOpen else {
        last = bar
        return bar
      }
      if !isWaiting {
        isWaiting = true
        NativeHooks.every(milliseconds: 100) { [weak self] in
          guard let self else { return false }
          if self.isOpen { return true }
          self.isWaiting = false
          self.closings += 1
          return false
        }
      }
      return last
    }
  }

  /// The inspector of Windows and Linux (#498): the bar under the session, its usage popover, a
  /// folder's from the sidebar, and the notes, in a popover under their button or in a window of
  /// their own. One for the window, made with the shell; its native widgets are made when they are
  /// first shown, once the toolkit runs.
  @MainActor
  final class InspectorScreen {
    let inspector: SessionInspector
    let notes: NotesPane
    let bar: ModelMirror<InspectorStatusBar?>
    let barMenus: BarMenus
    let barFitting = BarFitting()
    let notesButton: ModelMirror<NotesPane.Button>
    /// The widgets the popovers point at, given by SwiftCrossUI as it makes them.
    var usageAnchor: NativeElement?
    var notesAnchor: NativeElement?
    /// The application's window, which the notes' stays above.
    var window: NativeWindow?
    /// Where a group's row is in the sidebar.
    var folderAnchor: (SessionFolderKey) -> PopoverAnchor? = { _ in nil }

    private lazy var usage = LinesPopover(
      read: { [inspector] in inspector.usageLines },
      perform: { [inspector] in inspector.perform($0) })
    private lazy var folder = LinesPopover(
      read: { [inspector] in inspector.folderLines },
      perform: { [inspector] in inspector.perform($0) })
    private lazy var notesPopover = NativePopover()
    private var notesClosedAt = Date.distantPast
    private var shownNotes: ShownNotes?
    private var watches: [AnyObject] = []
    /// The size the notes' window was left at, while the application runs.
    private var notesWindowSize: (width: Double, height: Double)?

    /// The notes on screen.
    private struct ShownNotes {
      let opening: NotesPane.Opening
      let editing: NotesEditing
      let view: NativeNotesView
      let window: NativeNotesWindow?
      let header: InspectorWatch<NotesEditing.Header>
    }

    init(model: AppModel) {
      let inspector = SessionInspector(model: model)
      let notes = NotesPane.desktop(model: model)
      self.inspector = inspector
      self.notes = notes
      let barMenus = BarMenus()
      self.barMenus = barMenus
      bar = ModelMirror { barMenus.shown(inspector.statusBar) }
      notesButton = ModelMirror { notes.button }
    }

    /// Follows the selection, once the window is there.
    func start(in window: NativeWindow) {
      self.window = window
      inspector.follow()
      notes.onOpeningChanged { [weak self] in self?.showNotes() }
      notes.onLeaveWindow { [weak window] in window?.takeKeyboard() }
      notes.ignoresPress { [weak self] in
        self.map { Date().timeIntervalSince($0.notesClosedAt) < 0.3 } ?? false
      }
      watches = [
        // Another session's usage is another popover.
        InspectorWatch({ [inspector] in inspector.statusBar?.sessionID }) { [weak self] _ in
          self?.usage.close()
        },
        InspectorWatch({ [inspector] in inspector.presentedFolder }) { [weak self] in
          self?.showFolder($0)
        },
      ]
    }

    /// What is on screen, for the interface proof.
    var shown: (usage: Bool, folder: Bool, notes: Bool, notesText: String?) {
      (usage.isOpen, folder.isOpen, shownNotes != nil, shownNotes?.view.shownText)
    }

    var linksForProof: Int { shownNotes?.editing.links().count ?? 0 }

    /// Writes in the notes on screen as typing does: through their native view.
    func typeForProof(_ text: String) { shownNotes?.view.type(text) }

    // MARK: - Usage

    func toggleUsage() {
      if usage.isOpen {
        usage.close()
        return
      }
      guard !usage.hasJustClosed, let usageAnchor else { return }
      inspector.usageOpened()
      usage.open(at: PopoverAnchor(element: usageAnchor)) { [inspector] in
        inspector.usageClosed()
      }
    }

    private func showFolder(_ key: SessionFolderKey?) {
      guard let key else {
        folder.close()
        return
      }
      guard let anchor = folderAnchor(key) else {
        inspector.folderClosed(key)
        return
      }
      folder.open(at: anchor) { [inspector] in inspector.folderClosed(key) }
    }

    // MARK: - Notes

    private func showNotes() {
      let opening = notes.opening
      guard opening != shownNotes?.opening else { return }
      // The notes' window follows the selection: the same one, where the user put it.
      let kept = opening?.isDetached == true ? shownNotes?.window : nil
      putNotesAway(keepingWindow: kept != nil)
      guard let opening else { return }
      let editing = notes.editor(for: opening)
      let view = NativeNotesView(
        editing: editing, isDetached: opening.isDetached,
        move: { [notes] in opening.isDetached ? notes.attach() : notes.detach() },
        leave: { [notes] in notes.leave() })
      var detached: NativeNotesWindow?
      if opening.isDetached {
        let made =
          kept ?? NativeNotesWindow(size: notesWindowSize ?? notes.size, above: window)
        made.onClosed = { [notes] in notes.windowClosed(opening) }
        made.onActive = { [notes] in notes.windowIsActive($0) }
        detached = made
      }
      let header = InspectorWatch({ editing.header }) { header in
        view.show(header)
        detached?.setTitle(header.title)
      }
      shownNotes = ShownNotes(
        opening: opening, editing: editing, view: view, window: detached, header: header)
      if let detached {
        detached.open(view.element, takesKeyboard: opening.takesKeyboard)
      } else if let notesAnchor {
        view.setSize(notes.size)
        notesPopover.onClosed = { [weak self, notes] in
          self?.notesClosedAt = Date()
          notes.popoverClosed(opening)
        }
        notesPopover.open(view.element, at: PopoverAnchor(element: notesAnchor))
      } else {
        notes.popoverClosed(opening)
        return
      }
      if opening.takesKeyboard { view.focus() }
    }

    /// What the native editor holds and has not told yet, before the notes are written.
    func commitNotes() { shownNotes?.view.commit() }

    private func putNotesAway(keepingWindow: Bool = false) {
      guard let shown = shownNotes else { return }
      shownNotes = nil
      shown.header.cancel()
      shown.view.end()
      shown.editing.end()
      if let window = shown.window {
        guard !keepingWindow else { return }
        notesWindowSize = window.size ?? notesWindowSize
        window.close()
      } else {
        notesPopover.onClosed = nil
        notesPopover.close()
        notesClosedAt = Date()
      }
    }
  }

  /// The bar under the session: its agent, its effort, its usage — the Mac's status bar. On one
  /// line whatever its width: its buttons give up words together (#857).
  struct InspectorBar: View {
    @State var bar: ModelMirror<InspectorStatusBar?>
    @State var fitting: BarFitting
    let screen: InspectorScreen

    init(screen: InspectorScreen) {
      self.screen = screen
      _bar = State(wrappedValue: screen.bar)
      _fitting = State(wrappedValue: screen.barFitting)
    }

    var body: some View {
      if let shown = bar.value {
        let shape = shown.shape
        let density = fitting.density(of: shape)
        let titles = shown.titles(at: density)
        FittedBar(fitting: fitting, shape: shape, density: density) {
          HStack(spacing: 8) {
            // Quieter than the conversation above.
            menu(shown.agent, as: .agent, title: titles.agent, of: shown)
              .foregroundColor(.secondaryText)
            if let effort = shown.effort, let title = titles.effort {
              menu(effort, as: .effort, title: title, of: shown).foregroundColor(.secondaryText)
            }
            if let state = titles.state {
              Text(state).font(.ui(.caption)).foregroundColor(.secondaryText).fixedSize()
            }
            // What it takes when it is measured: without it, the bar would claim less than it needs.
            Spacer(minLength: 8)
            if let usage = shown.usage, let title = titles.usage {
              SymbolButton(
                title, look: .subtle, spoken: usage.spoken,
                native: { [screen] in screen.usageAnchor = $0 }
              ) {
                screen.toggleUsage()
              }
              .foregroundColor(.secondaryText)
              .help(usage.help)
              .fixedSize()
            }
            SymbolButton(titles.process, look: .subtle) {
              screen.inspector.run(shown.process.command, for: shown.sessionID)
            }
            .disabled(!shown.process.isEnabled)
            .fixedSize()
          }
          .padding(8)
        }
      }
    }

    private func menu(
      _ menu: InspectorStatusBar.Menu, as name: BarMenus.Name, title: String,
      of bar: InspectorStatusBar
    ) -> some View {
      var native = Menu(title) { Text("") }
      native.items = Self.items(menu.items, of: bar.sessionID, inspector: screen.inspector)
      let menus = screen.barMenus
      return native.subtleButton()
        .inspect(.onCreate) { menus.register($0, as: name) }
        .disabled(!menu.isEnabled).help(menu.help)
    }

    private static func items(
      _ items: [InspectorMenuItem], of id: SessionID, inspector: SessionInspector
    ) -> [MenuItem] {
      items.map { item -> MenuItem in
        switch item.kind {
        case .text: return .text(Text(item.title))
        case .separator: return .separator(Divider())
        case .effort(let level, let isOn):
          return .toggle(
            SwiftCrossUI.Toggle(
              item.title,
              isOn: Binding(
                get: { isOn }, set: { _ in inspector.setEffort(level, for: id) })))
        case .switchAgent(let target):
          return .button(
            SwiftCrossUI.Button(item.title) { inspector.switchAgent(to: target, for: id) })
        case .submenu(let children):
          var submenu = Menu(item.title) { Text("") }
          submenu.items = Self.items(children, of: id, inspector: inspector)
          return .submenu(submenu)
        }
      }
    }
  }

  /// The button of the session's notes, over its conversation; a dot when there are some.
  struct NotesButton: View {
    @State var button: ModelMirror<NotesPane.Button>
    let screen: InspectorScreen

    init(screen: InspectorScreen) {
      self.screen = screen
      _button = State(wrappedValue: screen.notesButton)
    }

    var body: some View {
      let shown = button.value
      SymbolButton(
        shown.title + (shown.hasNotes ? " •" : ""), symbol: .notes, look: .subtle,
        spoken: shown.spoken,
        native: { [screen] in screen.notesAnchor = $0 }
      ) {
        screen.notes.toggle()
      }
      .disabled(!shown.isEnabled)
    }
  }
#endif
