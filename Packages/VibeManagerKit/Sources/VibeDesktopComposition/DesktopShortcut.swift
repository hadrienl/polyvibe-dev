import Foundation

/// A keyboard shortcut of Polyvibe on Windows and Linux (#493): the same on both, written once.
///
/// The Mac's shortcuts take ⌘, which no terminal ever receives. Here the Mac's ⌘ is Ctrl+Shift, as
/// in Windows Terminal, GNOME Terminal and Konsole: Ctrl with a letter belongs to the terminal and
/// the agent in it (Ctrl+W, Ctrl+R, Ctrl+O, Ctrl+T…), and Ctrl+Shift with a letter is what terminal
/// emulators keep for themselves. The Mac's ⌥⌘ and ⇧⌘ are Alt+Shift. None is Ctrl+Alt, which is
/// AltGr on Windows and types `{`, `[`, `@` or `ą` on European keyboards; nor Ctrl+Shift+C or V,
/// the terminal's copy and paste; nor Ctrl+Shift+U, GTK's Unicode entry. A key the terminal would
/// receive alone — a function key, Ctrl+PgUp, Alt+arrow — is not taken for the whole window either:
/// htop, mc, vim and the shell use them. The full table, with what each Mac shortcut became and why,
/// is in ADR 0047.
public struct DesktopShortcut: Hashable, Sendable, CustomStringConvertible {
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
      self.rawValue = rawValue
    }

    /// The values of Windows' `VirtualKeyModifiers`.
    public static let control = Modifiers(rawValue: 1)
    public static let alt = Modifiers(rawValue: 2)
    public static let shift = Modifiers(rawValue: 4)
  }

  public enum Key: Hashable, Sendable {
    /// A letter (lowercase), a digit, `=`, `-` or `+`.
    case character(Character)
    case up, down, left, right, pageUp, pageDown, tab
    case function(Int)
  }

  /// Where the shortcut applies.
  public enum Scope: Hashable, Sendable {
    /// Anywhere in the window: the menu bar's accelerators on Windows, the application's on Linux.
    case window
    /// Only while the web view has the focus, as a browser's own keys (F5, Alt+Left, Ctrl+Tab):
    /// the web view registers them when it is ported (#506); the menu only writes them.
    case webView
  }

  public let key: Key
  public let modifiers: Modifiers
  public let scope: Scope

  public init(_ key: Key, _ modifiers: Modifiers = [], scope: Scope = .window) {
    self.key = key
    self.modifiers = modifiers
    self.scope = scope
  }

  /// The same keys, only while the web view has the focus.
  public var inWebView: DesktopShortcut {
    DesktopShortcut(key, modifiers, scope: .webView)
  }

  /// Ctrl+Shift with a letter: the Mac's ⌘ with it.
  public static func command(_ letter: Character) -> DesktopShortcut {
    DesktopShortcut(.character(letter), [.control, .shift])
  }

  /// Alt+Shift with a letter or a digit: the Mac's ⌥⌘ or ⇧⌘ with it.
  public static func option(_ character: Character) -> DesktopShortcut {
    DesktopShortcut(.character(character), [.alt, .shift])
  }

  /// As GTK parses an accelerator: `<Control><Shift>n`, `<Control>Page_Down`, `F6`.
  public var gtkAccelerator: String {
    var accelerator = ""
    if modifiers.contains(.control) { accelerator += "<Control>" }
    if modifiers.contains(.alt) { accelerator += "<Alt>" }
    if modifiers.contains(.shift) { accelerator += "<Shift>" }
    switch key {
    case .character("="): accelerator += "equal"
    case .character("-"): accelerator += "minus"
    case .character("+"): accelerator += "plus"
    case .character(let character): accelerator += String(character)
    case .up: accelerator += "Up"
    case .down: accelerator += "Down"
    case .left: accelerator += "Left"
    case .right: accelerator += "Right"
    case .pageUp: accelerator += "Page_Up"
    case .pageDown: accelerator += "Page_Down"
    case .tab: accelerator += "Tab"
    case .function(let number): accelerator += "F\(number)"
    }
    return accelerator
  }

  /// As Windows and GNOME write it beside a menu item: `Ctrl+Shift+N`.
  public var description: String {
    var parts: [String] = []
    if modifiers.contains(.control) { parts.append("Ctrl") }
    if modifiers.contains(.alt) { parts.append("Alt") }
    if modifiers.contains(.shift) { parts.append("Shift") }
    switch key {
    case .character(let character): parts.append(String(character).uppercased())
    case .up: parts.append("Up")
    case .down: parts.append("Down")
    case .left: parts.append("Left")
    case .right: parts.append("Right")
    case .pageUp: parts.append("PgUp")
    case .pageDown: parts.append("PgDn")
    case .tab: parts.append("Tab")
    case .function(let number): parts.append("F\(number)")
    }
    return parts.joined(separator: "+")
  }

  /// Whether a terminal with the focus would receive these keys, were the window not to take them:
  /// anything but Ctrl+Shift or Alt+Shift with a key. The exceptions are the terminal emulators' own
  /// — Ctrl with a digit, Ctrl+=, Ctrl+- and Ctrl+0, the sessions and the zoom, as Windows Terminal
  /// and GNOME Terminal take them from their tabs and their text.
  public var reachesTerminal: Bool {
    let control = modifiers.contains(.control)
    let alt = modifiers.contains(.alt)
    if modifiers.contains(.shift) && (control || alt) { return false }
    if control && !alt && modifiers.subtracting(.control).isEmpty,
      case .character(let character) = key, character.isNumber || "=-".contains(character)
    {
      return false
    }
    return true
  }

  /// A shortcut the system or the terminal keeps for itself, which no command may take: what the
  /// tests check the whole table against.
  public var isReserved: Bool {
    let control = modifiers.contains(.control)
    let alt = modifiers.contains(.alt)
    let shift = modifiers.contains(.shift)
    // AltGr on Windows; the desktop's own on GNOME and KDE (Ctrl+Alt+T, Ctrl+Alt+arrows…).
    if control && alt { return true }
    switch key {
    case .character(let character):
      if character.isLetter {
        // Ctrl+letter and Alt+letter reach the terminal, and Alt+letter opens Windows' menus.
        if !shift { return true }
        // The terminal's copy and paste; GTK's Unicode entry.
        if control && "cvu".contains(character) { return true }
      }
      return false
    case .tab:
      // Alt+Tab and Alt+Shift+Tab switch windows on every desktop; Ctrl+Tab leaves a terminal or a
      // text view for the next control, which a keyboard alone needs — a browser's in a web view.
      return alt || (control && scope == .window)
    case .function(4):
      // Alt+F4 closes the window, Ctrl+F4 a document.
      return alt
    case .function(10):
      // F10 opens GTK's menu, Shift+F10 the context menu, everywhere.
      return true
    case .function(let number):
      // GNOME's and KDE's Alt+F1, F2, F7, F8, F10.
      return alt && [1, 2, 7, 8, 10].contains(number)
    default:
      return false
    }
  }
}
