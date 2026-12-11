import Foundation
import VibeApplication
import VibeDomain
import VibePresentation

/// What the Windows and Linux application gives the models from its windows (#493): SwiftCrossUI's
/// answers, which this module does not import. Every hook has a default that does nothing, so that
/// a test composes the application without a window.
public struct DesktopHooks: Sendable {
  /// Brings the window forward.
  public var activate: @MainActor () -> Void
  /// Shows an error the user should see.
  public var presentError: @MainActor (any Error) -> Void
  /// Whether the application's window is in front.
  public var isApplicationActive: @MainActor () -> Bool
  /// Shows a file in the system's file manager: Explorer, Files.
  public var reveal: @MainActor (URL) -> Void
  /// Opens an address with the system's own application.
  public var openURL: @MainActor (URL) -> Void
  /// Puts a text on the clipboard.
  public var copy: @MainActor (String) -> Void
  /// Says that a gesture did nothing.
  public var beep: @MainActor () -> Void

  public init(
    activate: @escaping @MainActor () -> Void = {},
    presentError: @escaping @MainActor (any Error) -> Void = { _ in },
    isApplicationActive: @escaping @MainActor () -> Bool = { true },
    reveal: @escaping @MainActor (URL) -> Void = { _ in },
    openURL: @escaping @MainActor (URL) -> Void = { _ in },
    copy: @escaping @MainActor (String) -> Void = { _ in },
    beep: @escaping @MainActor () -> Void = {}
  ) {
    self.activate = activate
    self.presentError = presentError
    self.isApplicationActive = isApplicationActive
    self.reveal = reveal
    self.openURL = openURL
    self.copy = copy
    self.beep = beep
  }
}

extension Notification.Name {
  /// Posted by the window when the application comes to the front, and when it leaves it: what
  /// `NSApplication` posts on the Mac (#417).
  public static let desktopApplicationDidBecomeActive = Notification.Name(
    "PolyvibeDesktopApplicationDidBecomeActive")
  public static let desktopApplicationWillResignActive = Notification.Name(
    "PolyvibeDesktopApplicationWillResignActive")
}

extension AppModelPlatform {
  /// The application of Windows and Linux (#493).
  ///
  /// What the views of later tickets bring is not here yet, and says so rather than pretending:
  /// no text field gives its undo to the model (`undoTextEditing` answers that none has the
  /// keyboard), the keyboard is left where it goes when Open Quickly closes, an unknown symbol is
  /// described by its name, every symbol counts as drawable so that no palette loses one, the
  /// project icons are kept as PNG data until a view draws them, and Read Last Output reads the
  /// terminal rather than the conversation, whose Markdown comes with #495.
  @MainActor public static func desktop(_ hooks: DesktopHooks) -> AppModelPlatform {
    AppModelPlatform(
      activate: hooks.activate,
      presentError: hooks.presentError,
      didBecomeActive: .desktopApplicationDidBecomeActive,
      willResignActive: .desktopApplicationWillResignActive,
      undoTextEditing: { _ in false },
      describeSymbol: { $0.replacingOccurrences(of: ".", with: " ") },
      makeIcons: { SessionIconLibrary<Data>(store: $0, decode: { $0 }) },
      keyboardFocus: .none,
      isSymbolDrawable: { _ in true },
      makeNotes: { store, fileLocation in
        NotesModel(
          store: store, fileLocation: fileLocation, timing: NotesSaveTiming(),
          sleep: { try await Task.sleep(for: $0) }, now: { Date() }, opener: nil,
          makeContent: { PlainNotesText() }, isOptionKeyDown: { false },
          showInFileManager: hooks.reveal, copy: hooks.copy)
      },
      lastAgentMessage: { _ in nil })
  }
}

/// The text of a session's notes, plain: the editor of #498 will hold its own. Positions are in
/// UTF-16, as the model gives them.
@MainActor
final class PlainNotesText: NotesText {
  private(set) var string = ""

  func setString(_ string: String) {
    self.string = string
  }

  func insert(_ string: String, at location: Int) {
    var units = Array(self.string.utf16)
    units.insert(contentsOf: string.utf16, at: min(max(location, 0), units.count))
    self.string = String(decoding: units, as: UTF16.self)
  }

  func deleteCharacters(in range: NSRange) {
    var units = Array(string.utf16)
    let lower = min(max(range.location, 0), units.count)
    let upper = min(lower + max(range.length, 0), units.count)
    units.removeSubrange(lower..<upper)
    string = String(decoding: units, as: UTF16.self)
  }
}
