import Foundation

/// The dictation of the companion's composer (#701), as plain values: the phases a dictation goes
/// through, and where the text heard goes in the draft. The microphone and iOS's speech
/// recognition are the application's (`DictationController`); this is what is tested without
/// them.
///
/// As on the Mac (#340), nothing is ever sent: the text is put in the draft, at the cursor, beside
/// what is already written, for the user to read over and send.
public struct CompanionDictation: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case idle
    /// The microphone asked for, the language's model installed, the microphone opened.
    case preparing
    /// The microphone open: what is heard is written in the draft as it is recognized.
    case listening
    /// Stopped by the user: the last words are still being recognized, into the draft.
    case finishing
  }

  /// What stopped a dictation, said until it is dismissed. Thrown by the speech recognition.
  public enum Problem: Error, Equatable, Sendable {
    case microphoneDenied
    /// None of the user's languages is transcribed on this device.
    case unsupportedLanguage
    /// The language's model could not be installed.
    case modelUnavailable
    /// The microphone could not be opened: a call, another application.
    case microphoneUnavailable
    case failed
  }

  /// What the speech recognition is to do after a change.
  public enum Command: Equatable, Sendable {
    case none
    /// Ask for the microphone, prepare the language and listen, for this dictation.
    case start(attempt: Int)
    /// Close the microphone, and recognize what was said to its end.
    case finish
    /// Close the microphone and drop what was not recognized yet: what is in the draft stays.
    case cancel
  }

  public private(set) var phase = Phase.idle
  public private(set) var problem: Problem?
  /// Counts the dictations: what an earlier one still hands over is told apart, and dropped.
  public private(set) var attempt = 0
  private var insertion: DictationInsertion?

  public init() {}

  /// Whether the microphone is open, or about to be.
  public var isActive: Bool { phase != .idle }

  /// The composer's button: a dictation starts where the cursor is, or the one under way stops.
  /// - Parameter cursor: the end of the selection, in UTF-16 units; `nil` for the end of the
  ///   draft.
  public mutating func toggle(draft: String, cursor: Int?) -> Command {
    switch phase {
    case .idle:
      attempt += 1
      problem = nil
      insertion = DictationInsertion(draft: draft, cursor: cursor)
      phase = .preparing
      return .start(attempt: attempt)
    case .listening:
      phase = .finishing
      return .finish
    case .preparing, .finishing:
      end()
      return .cancel
    }
  }

  /// The microphone open for `attempt`.
  /// - Returns: whether the dictation still wants it: stopped meanwhile, it is closed again.
  public mutating func didStartListening(attempt: Int) -> Bool {
    guard attempt == self.attempt, phase == .preparing else { return false }
    phase = .listening
    return true
  }

  /// What the speech recognition heard for `attempt`: a volatile text replaces the previous one, a
  /// final one is kept.
  /// - Returns: the draft as it now is, or `nil` when it does not change.
  public mutating func hear(_ text: String, isFinal: Bool, attempt: Int) -> DictationEdit? {
    guard attempt == self.attempt, phase == .listening || phase == .finishing,
      var insertion
    else { return nil }
    let edit = insertion.hear(text, isFinal: isFinal)
    self.insertion = insertion
    return edit
  }

  /// The draft changed. Unless it is what the dictation wrote, the user typed or sent it: the
  /// dictation stops there, rather than write over the user's text.
  public mutating func draftChanged(_ draft: String) -> Command {
    guard isActive, let insertion, draft != insertion.written else { return .none }
    end()
    return .cancel
  }

  /// The recognition of `attempt` came to its end.
  public mutating func didFinish(attempt: Int) {
    guard attempt == self.attempt, isActive else { return }
    end()
  }

  /// `attempt` stopped on `problem`; what it wrote in the draft stays.
  /// - Returns: whether it was the dictation under way, the problem now said.
  @discardableResult
  public mutating func fail(_ problem: Problem, attempt: Int) -> Bool {
    guard attempt == self.attempt, isActive else { return false }
    end()
    self.problem = problem
    return true
  }

  /// The conversation left, or the application put in the background: the microphone is never
  /// left open behind the user. What was recognized stays in the draft.
  public mutating func release() -> Command {
    guard isActive else { return .none }
    end()
    return .cancel
  }

  public mutating func dismissProblem() {
    problem = nil
  }

  private mutating func end() {
    phase = .idle
    insertion = nil
  }
}

/// The draft as a dictation leaves it, and the cursor after the text it wrote, in UTF-16 units.
public struct DictationEdit: Equatable, Sendable {
  public let draft: String
  public let cursor: Int

  public init(draft: String, cursor: Int) {
    self.draft = draft
    self.cursor = cursor
  }
}

/// Where a dictation writes: between the text before the cursor and the text after it, which are
/// kept as they were. The text heard is written there whole at each result, its volatile end
/// replaced as the recognition revises it.
public struct DictationInsertion: Equatable, Sendable {
  public let before: String
  public let after: String
  /// The sentences recognized for good.
  public private(set) var finalized: [String] = []
  /// The end being recognized, which the next result replaces.
  public private(set) var volatile = ""
  /// The draft as the dictation last left it: another one is the user's.
  public private(set) var written: String

  /// - Parameter cursor: in UTF-16 units, as the text field gives it; `nil`, or past the end, for
  ///   the end of the draft. Inside a character, the character is kept whole before the cursor.
  public init(draft: String, cursor: Int?) {
    let length = draft.utf16.count
    let offset = min(max(cursor ?? length, 0), length)
    var index = draft.utf16.index(draft.startIndex, offsetBy: offset)
    while index > draft.startIndex, index.samePosition(in: draft) == nil {
      index = draft.utf16.index(before: index)
    }
    before = String(draft[..<index])
    after = String(draft[index...])
    written = draft
  }

  /// The text heard so far, as it is written.
  public var heard: String {
    (finalized + [volatile])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  public mutating func hear(_ text: String, isFinal: Bool) -> DictationEdit? {
    if isFinal {
      finalized.append(text)
      volatile = ""
    } else {
      volatile = text
    }
    let heard = heard
    let opening = before + Self.space(between: before.last, and: heard.first) + heard
    let draft = opening + Self.space(between: heard.last, and: after.first) + after
    guard draft != written else { return nil }
    written = draft
    return DictationEdit(draft: draft, cursor: opening.utf16.count)
  }

  /// A space between two texts put side by side, unless one is empty or the join already has
  /// one, or the second starts with punctuation that sticks to the word before it.
  static func space(between last: Character?, and first: Character?) -> String {
    guard let last, let first, !last.isWhitespace, !first.isWhitespace else { return "" }
    return ".,;:!?…)]}".contains(first) ? "" : " "
  }
}

/// The language a dictation is transcribed in: the device's, else the next of the user's that
/// the device transcribes.
public enum DictationLanguage {
  /// The first of `preferred` that `supported` has: the same language and script, in the same
  /// region if one is, else in another.
  public static func choose(preferred: [Locale], supported: [Locale]) -> Locale? {
    let candidates = supported.map { (locale: $0, key: Key($0)) }
    for wanted in preferred.map(Key.init) {
      let sameLanguage = candidates.filter {
        $0.key.language == wanted.language && $0.key.script == wanted.script
      }
      if let match = sameLanguage.first(where: { $0.key.region == wanted.region })
        ?? sameLanguage.first
      {
        return match.locale
      }
    }
    return nil
  }

  /// A locale's language, script and region, the script and region implied when it names none:
  /// `zh-TW` is written in Traditional Chinese, `fr` is French of France.
  private struct Key {
    let language: String?
    let script: String?
    let region: String?

    init(_ locale: Locale) {
      let maximal = Locale.Language(
        identifier: Locale.Language(identifier: locale.identifier(.bcp47)).maximalIdentifier)
      language = maximal.languageCode?.identifier
      script = maximal.script?.identifier
      region = locale.region?.identifier ?? maximal.region?.identifier
    }
  }
}
