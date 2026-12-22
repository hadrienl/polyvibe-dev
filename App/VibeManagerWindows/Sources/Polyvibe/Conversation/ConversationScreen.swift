#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeConversationDocument
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinSDK
    import WinUI
    import WinUIBackend
  #elseif os(Linux)
    import CGtk
    import Gtk
    import GtkBackend
  #endif

  #if os(Windows)
    typealias NativeConversationView = WinUIConversationView
  #else
    typealias NativeConversationView = GtkConversationView
  #endif

  /// The conversation of the session selected (#495): the reader of the shared model, and the
  /// native text view it writes into. One for the window, made with the shell: the view is the
  /// same whichever session is shown, the reader changes its model.
  @MainActor
  final class ConversationScreen {
    let reader = ConversationReader()
    /// What is typed in the composer.
    let composer = FieldText()
    private var shownID: SessionID?
    private var hasShown = false

    /// The native view, made when SwiftCrossUI first lays the detail out — once the toolkit runs —
    /// with what the reader already wrote.
    private(set) lazy var native: NativeConversationView = {
      let native = NativeConversationView()
      native.perform = { [weak reader] action in reader?.perform(action) }
      native.reachedTop = { [weak reader] in reader?.showEarlier() }
      reader.view = native
      if !reader.shown.isEmpty {
        native.apply(ConversationTextChange(range: 0..<0, blocks: reader.shown, kind: .replaced))
      }
      return native
    }()

    init() {
      reader.openURL = { Self.open($0) }
      reader.reveal = { NativeHooks.reveal(path: $0) }
    }

    func draft(of model: ConversationModel) -> SwiftCrossUI.Binding<String> {
      composer.binding(of: model, get: { model.draft }, set: { model.draft = $0 })
    }

    /// Shows a session's conversation, or none.
    func show(_ session: WorkSession?, in workspace: ConversationWorkspace) {
      guard session?.id != shownID || !hasShown else { return }
      hasShown = true
      shownID = session?.id
      let model = session.map { workspace.show($0) }
      reader.show(
        model,
        workingDirectory: session.flatMap { RestartSession.workingDirectoryPath(of: $0) })
    }

    /// Opens a web or mail address in the default browser or mail application: the reader lets
    /// out nothing else (`MarkdownDocument.safeLink`).
    private static func open(_ url: URL) {
      #if os(Windows)
        _ = "open".withCString(encodedAs: UTF16.self) { verb in
          url.absoluteString.withCString(encodedAs: UTF16.self) { address in
            // Opens outside: a web or mail address, checked by `ConversationReader.perform`.
            ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
          }
        }
      #else
        // Opens outside: a web or mail address, checked by `ConversationReader.perform`.
        _ = g_app_info_launch_default_for_uri(url.absoluteString, nil, nil)
      #endif
    }
  }

  struct DesktopConversationThemes: Equatable {
    let light: ConversationTheme
    let dark: ConversationTheme

    @MainActor init(workspace: ConversationWorkspace, session: String?) {
      func resolved(_ dark: Bool) -> ConversationTheme {
        workspace.themes.displayed(
          workspace.appearance, session: session, isDark: dark,
          increasedContrast: false, reducedTransparency: false)
      }
      light = resolved(false)
      dark = resolved(true)
    }
  }

  #if os(Linux)
    /// The conversation's text view in SwiftCrossUI's layout, as large as the detail.
    struct ConversationContent: GtkWidgetRepresentable {
      let screen: ConversationScreen
      let themes: DesktopConversationThemes

      func makeGtkWidget(context: Context) -> Gtk.ScrolledWindow {
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
        return screen.native.scrolled
      }

      func updateGtkWidget(_: Gtk.ScrolledWindow, context: Context) {
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, gtkWidget _: Gtk.ScrolledWindow, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 640, proposal.height ?? 400)
      }
    }
  #else
    /// The conversation's text view in SwiftCrossUI's layout, as large as the detail.
    struct ConversationContent: WinUIElementRepresentable {
      let screen: ConversationScreen
      let themes: DesktopConversationThemes

      func makeWinUIElement(context: Context) -> WinUI.Grid {
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
        return screen.native.page
      }

      func updateWinUIElement(_: WinUI.Grid, context: Context) {
        screen.native.applyTheme(
          context.environment.colorScheme == .dark ? themes.dark : themes.light)
      }

      func sizeThatFits(
        _ proposal: ProposedViewSize, winUIElement _: WinUI.Grid, context _: Context
      ) -> ViewSize {
        ViewSize(proposal.width ?? 640, proposal.height ?? 400)
      }
    }
  #endif
#endif
