#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeConversationDocument
  import VibeDesktopComposition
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
    let reader: ConversationReader
    /// The overview beside it (#903).
    let overview: ConversationOverviewDriver
    /// What is typed in the composer.
    let composer = FieldText()
    let composerFocus = ComposerFocus()
    let composerRoom = EditorRoom()
    /// The images of the messages (#913): WinUI reads them from files, GTK from memory.
    private let pictures: ConversationPictures
    private var shownID: SessionID?
    private var hasShown = false
    /// What the model puts in the composer itself: a message sent, a command chosen, a dictation.
    private var draft: ModelWatch<String>?
    /// Whether what a session's conversation says can be asked about in its aside (#921).
    var offersAside: @MainActor (SessionID) -> Bool = { _ in false }
    private var aside: ModelWatch<Bool>?

    /// The native view, made when SwiftCrossUI first lays the detail out — once the toolkit runs —
    /// with what the reader already wrote.
    private(set) lazy var native: NativeConversationView = {
      let native = NativeConversationView()
      native.pictures = pictures
      native.perform = { [weak reader] action in
        guard case .aside = action else {
          reader?.perform(action)
          return
        }
        // Once the menu it was chosen in is closed: that takes the keyboard back.
        NativeHooks.afterIdle { reader?.perform(action) }
      }
      native.reachedTop = { [weak reader] in reader?.showEarlier() }
      native.reachedEnd = { [weak reader] in reader?.showLater() }
      reader.view = native
      if !reader.shown.isEmpty {
        native.apply(ConversationTextChange(range: 0..<0, blocks: reader.shown, kind: .replaced))
      }
      native.connect(overview)
      return native
    }()

    /// - Parameter dataDirectory: the application's own folder, which one copy of it uses at a time.
    init(dataDirectory: URL) {
      let codec = DesktopImageCodec()
      #if os(Windows)
        let writesFiles = true
      #else
        let writesFiles = false
      #endif
      pictures = ConversationPictures(
        folder: dataDirectory.appendingPathComponent("ConversationPictures", isDirectory: true),
        writesFiles: writesFiles, encode: { try codec.conversationPicture($0, side: $1) })
      reader = ConversationReader()
      overview = ConversationOverviewDriver(reader: reader)
      overview.revealed = { Announcer.announce(MomentLook.description(of: $0)) }
      // The shortcut moves nothing: it says what it did.
      overview.bookmarked = {
        Announcer.announce(ConversationOverviewDriver.said(bookmarked: $0))
      }
      reader.openURL = { Self.open($0) }
      reader.reveal = { NativeHooks.reveal(path: $0) }
      reader.viewPicture = { [pictures] attachment in
        Task {
          // Opens outside: a PNG the application has just written, never the file of a transcript.
          if let copy = await pictures.copy(of: attachment) { Self.open(copy) }
        }
      }
    }

    /// The field's own text, never the model's: read while the window is laid out, `model.draft`
    /// would have it all laid out again at each key (#890). `showDraft` writes the model's.
    func draft(of model: ConversationModel) -> SwiftCrossUI.Binding<String> {
      composer.ownBinding(of: model, get: { model.draft }, set: { model.draft = $0 })
    }

    /// Puts the model's text in the composer when it is another, the caret at its end.
    func showDraft() {
      guard composer.showModel(), let field = composer.element else { return }
      NativeInput.moveCaretToEnd(of: field)
    }

    /// Nothing is laid out for it here: the field sees to its height itself.
    private func follow(_ model: ConversationModel?) {
      draft = model.map { model in
        ModelWatch({ model.draft }) { [weak self] _ in self?.showDraft() }
      }
      aside = model.map { model in
        ModelWatch({ [offersAside] in offersAside(model.sessionID) }) {
          if model.offersAside != $0 { model.offersAside = $0 }
        }
      }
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
      SpeechScreen.show(model)
      // On a later turn: this is called while the models are read, which would read the draft too.
      Task { @MainActor [weak self] in
        guard let self, reader.model === model else { return }
        follow(model)
      }
    }

    /// Opens a web or mail address in the default browser or mail application: the reader lets
    /// out nothing else (`MarkdownDocument.safeLink`).
    static func open(_ url: URL) {
      #if os(Windows)
        // A file by its path: Windows reads an accent escaped in an address as others.
        let target =
          url.isFileURL
          ? url.path.replacingOccurrences(of: "/", with: "\\") : url.absoluteString
        _ = "open".withCString(encodedAs: UTF16.self) { verb in
          target.withCString(encodedAs: UTF16.self) { address in
            // Opens outside: a web or mail address, checked by `ConversationReader.perform`, or an
            // image the application wrote.
            ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
          }
        }
      #else
        // Opens outside: a web or mail address, checked by `ConversationReader.perform`, or an image
        // the application wrote.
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
          increasedContrast: DesktopDisplay.shared.increasedContrast,
          reducedTransparency: false)
      }
      light = resolved(false)
      dark = resolved(true)
    }
  }
#endif
