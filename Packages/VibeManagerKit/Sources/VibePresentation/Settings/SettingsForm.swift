import Foundation
import VibeApplication
import VibeDomain

/// A text of the settings window (#499): translated from a catalog, or shown as it is — a name,
/// a path, a version.
public enum SettingsText: Equatable, Sendable {
  case localized(LocalizedStringResource)
  case verbatim(String)

  /// The text in the language of the application.
  public var string: String {
    switch self {
    case .localized(let resource): String(localized: resource)
    case .verbatim(let string): string
    }
  }
}

/// One choice of a setting that offers several.
public struct SettingsOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: SettingsText
  /// The theme the choice is, drawn small under the menu as the Mac's cards are.
  public let theme: ConversationTheme?

  public init(id: String, title: SettingsText, theme: ConversationTheme? = nil) {
    self.id = id
    self.title = title
    self.theme = theme
  }

  /// The longest free name a menu of Windows and Linux shows whole (#828): past an avatar's 60
  /// characters and a model's identifier, whose middle tells one from another.
  package static let menuTitleLimit = 64

  /// The title in a menu, which is as wide as its longest line: a free name — a model's, a theme
  /// that is gone — is cut in its middle, a text of the application is not.
  public var menuTitle: String {
    switch title {
    case .localized: title.string
    case .verbatim(let name): DrawerSnapshot.tabTitle(name, limit: Self.menuTitleLimit)
    }
  }
}

/// A question a button asks before it acts: what it does cannot be undone.
public struct SettingsConfirmation: Equatable, Sendable {
  public let title: SettingsText
  public let message: SettingsText
  /// The button that acts; the other one cancels.
  public let confirm: SettingsText

  public init(title: SettingsText, message: SettingsText, confirm: SettingsText) {
    self.title = title
    self.message = message
    self.confirm = confirm
  }
}

/// A button of a row: Remove, Detect Again, Restore Defaults.
public struct SettingsButton: Identifiable {
  public let id: String
  public let title: SettingsText
  public let isEnabled: Bool
  /// Asked first, when set.
  public let confirmation: SettingsConfirmation?
  public let perform: @MainActor () -> Void

  public init(
    id: String, title: SettingsText, isEnabled: Bool = true,
    confirmation: SettingsConfirmation? = nil, perform: @escaping @MainActor () -> Void
  ) {
    self.id = id
    self.title = title
    self.isEnabled = isEnabled
    self.confirmation = confirmation
    self.perform = perform
  }
}

/// A setting as the settings window of Windows and Linux draws it (#499): its words, its current
/// value, and what changing it calls on the model — the very calls of the Mac's views, which
/// write to the same stores.
public struct SettingsRow: Identifiable {
  public enum Control {
    case toggle(isOn: Bool, set: @MainActor (Bool) -> Void)
    case choice(selection: String, options: [SettingsOption], set: @MainActor (String) -> Void)
    case stepper(value: Int, range: ClosedRange<Int>, set: @MainActor (Int) -> Void)
    /// A text kept as it is typed. `text` is what it was when the row was made, which says whether to
    /// draw it again; the field itself follows `get`, which reads the model: `text` is late by the
    /// letters typed since, and would be written over them (#887).
    case editor(
      text: String, get: @MainActor () -> String, set: @MainActor (String) -> Void)
    case field(
      text: String, get: @MainActor () -> String, set: @MainActor (String) -> Void)
    /// A text typed, then given with the button: whether it was taken, which empties the field.
    case entry(
      placeholder: SettingsText, submit: SettingsText, perform: @MainActor (String) -> Bool)
    /// A value read, not set: a path, a version.
    case value(SettingsText)
    /// A colour, `#RRGGBB`, shown beside the title.
    case swatch(hex: String)
    /// The title alone: a sentence.
    case text
  }

  /// How the row's words read: as they are, or as a warning.
  public enum Tone: Hashable, Sendable {
    case normal
    case warning
    case success
  }

  public let id: String
  public let title: SettingsText
  public let detail: SettingsText?
  public let tone: Tone
  public let isEnabled: Bool
  public let control: Control
  public let buttons: [SettingsButton]
  /// The session symbol the row is about, drawn before its title: the name SF Symbols gives it.
  public let symbolName: String?

  public init(
    id: String, title: SettingsText, detail: SettingsText? = nil, tone: Tone = .normal,
    isEnabled: Bool = true, control: Control, buttons: [SettingsButton] = [],
    symbolName: String? = nil
  ) {
    self.symbolName = symbolName
    self.id = id
    self.title = title
    self.detail = detail
    self.tone = tone
    self.isEnabled = isEnabled
    self.control = control
    self.buttons = buttons
  }
}

/// A section of a page: a title, its rows, and the sentence under them.
public struct SettingsFormSection: Identifiable {
  public let id: String
  public let title: SettingsText?
  public let rows: [SettingsRow]
  public let footer: SettingsText?

  public init(id: String, title: SettingsText?, rows: [SettingsRow], footer: SettingsText? = nil) {
    self.id = id
    self.title = title
    self.rows = rows
    self.footer = footer
  }
}

// What a view compares to know whether to draw a page again: the words and the values, never the
// calls, which are made anew at each reading.
extension SettingsRow.Control: Equatable {
  public static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.toggle(let a, _), .toggle(let b, _)): a == b
    case (.choice(let a, let x, _), .choice(let b, let y, _)): a == b && x == y
    case (.stepper(let a, let x, _), .stepper(let b, let y, _)): a == b && x == y
    case (.field(let a, _, _), .field(let b, _, _)), (.editor(let a, _, _), .editor(let b, _, _)):
      a == b
    case (.entry(let a, let x, _), .entry(let b, let y, _)): a == b && x == y
    case (.value(let a), .value(let b)): a == b
    case (.swatch(let a), .swatch(let b)): a == b
    case (.text, .text): true
    default: false
    }
  }
}

extension SettingsButton: Equatable {
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.title == rhs.title && lhs.isEnabled == rhs.isEnabled
      && lhs.confirmation == rhs.confirmation
  }
}

extension SettingsRow: Equatable {
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.title == rhs.title && lhs.detail == rhs.detail
      && lhs.tone == rhs.tone && lhs.isEnabled == rhs.isEnabled && lhs.control == rhs.control
      && lhs.buttons == rhs.buttons && lhs.symbolName == rhs.symbolName
  }
}

extension SettingsFormSection: Equatable {
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.title == rhs.title && lhs.rows == rhs.rows && lhs.footer == rhs.footer
  }
}

extension SettingsFormSection {
  /// Every text of the section, as a screen shows them: titles, details, choices, buttons and the
  /// questions they ask. What the tests read for a word that must not be on screen.
  public var texts: [SettingsText] {
    var texts = [title, footer].compactMap { $0 }
    for row in rows {
      texts.append(row.title)
      if let detail = row.detail { texts.append(detail) }
      switch row.control {
      case .choice(_, let options, _): texts += options.map(\.title)
      case .entry(let placeholder, let submit, _): texts += [placeholder, submit]
      case .value(let value): texts.append(value)
      default: break
      }
      for button in row.buttons {
        texts.append(button.title)
        if let confirmation = button.confirmation {
          texts += [confirmation.title, confirmation.message, confirmation.confirm]
        }
      }
    }
    return texts
  }
}
