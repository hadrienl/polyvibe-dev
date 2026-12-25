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
    /// This device has no speech recognition of its own.
    case deviceUnsupported
    /// None of the user's languages is transcribed on this device.
    case unsupportedLanguage
    /// iOS would not keep one more language's model for the application.
    case languageNotReserved
    /// The language's model could not be installed.
    case modelUnavailable
    /// The microphone could not be opened, or was taken before anything was heard: a call,
    /// another application, a headset gone.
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

  /// What a result of the recognition does to the draft.
  public enum Hearing: Equatable, Sendable {
    /// Nothing: an earlier dictation's, or the same text again.
    case unchanged
    case edit(DictationEdit)
    /// The user wrote in the draft since the dictation did: it stops rather than write over it.
    case stopped
  }

  public private(set) var phase = Phase.idle
  public private(set) var problem: Problem?
  /// Counts the dictations: what an earlier one still hands over is told apart, and dropped.
  public private(set) var attempt = 0
  /// How far the language's model is downloaded, while the dictation waits for it.
  public private(set) var download: Double?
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

  /// The language's model downloaded as far as `fraction`, for `attempt`.
  public mutating func downloading(_ fraction: Double, attempt: Int) {
    guard attempt == self.attempt, phase == .preparing else { return }
    download = min(max(fraction, 0), 1)
  }

  /// The microphone open for `attempt`.
  /// - Returns: whether the dictation still wants it: stopped meanwhile, it is closed again.
  public mutating func didStartListening(attempt: Int) -> Bool {
    guard attempt == self.attempt, phase == .preparing else { return false }
    phase = .listening
    download = nil
    return true
  }

  /// What the speech recognition heard for `attempt`: a volatile text replaces the previous one, a
  /// final one is kept.
  /// - Parameter draft: the draft as it is now: changed by the user since the dictation wrote it,
  ///   the dictation stops, and the user's keystroke stays.
  public mutating func hear(_ text: String, isFinal: Bool, attempt: Int, draft: String)
    -> Hearing
  {
    guard attempt == self.attempt, phase == .listening || phase == .finishing,
      var insertion
    else { return .unchanged }
    guard draft == insertion.written else {
      end()
      return .stopped
    }
    let edit = insertion.hear(text, isFinal: isFinal)
    self.insertion = insertion
    return edit.map(Hearing.edit) ?? .unchanged
  }

  /// The draft changed. Unless it is what the dictation wrote, the user typed or sent it: the
  /// dictation stops there, rather than write over the user's text.
  public mutating func draftChanged(_ draft: String) -> Command {
    guard isActive, let insertion, draft != insertion.written else { return .none }
    end()
    return .cancel
  }

  /// The microphone taken away from `attempt` — a call, a headset gone, the audio reconfigured.
  /// What was heard is recognized to its end, as when the user stops; with nothing heard yet, the
  /// dictation stops on the problem.
  public mutating func interrupt(attempt: Int) -> Command {
    guard attempt == self.attempt else { return .none }
    switch phase {
    case .listening where insertion?.heard.isEmpty == false:
      phase = .finishing
      return .finish
    case .preparing, .listening:
      end()
      problem = .microphoneUnavailable
      return .cancel
    case .idle, .finishing:
      return .none
    }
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
    download = nil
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
  /// The sentences recognized for good, with the spacing the recognition gave them.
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

  /// The text heard so far, as it is written: the recognition's own spacing between its results
  /// kept, a space added only where two words of a spaced language would touch.
  public var heard: String {
    let joined = (finalized + [volatile]).reduce("") { text, segment in
      text + Self.space(between: text.last, and: segment.first) + segment
    }
    return joined.trimmingCharacters(in: .whitespacesAndNewlines)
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
  /// one, the second starts with punctuation that sticks to the word before it, or either side is
  /// Chinese or Japanese, which put no space between words. Korean does, and gets one.
  static func space(between last: Character?, and first: Character?) -> String {
    guard let last, let first, !last.isWhitespace, !first.isWhitespace,
      !closing.contains(first), !isUnspaced(last), !isUnspaced(first)
    else { return "" }
    return " "
  }

  /// Punctuation written against the word before it.
  private static let closing: Set<Character> = [
    ".", ",", ";", ":", "!", "?", "…", ")", "]", "}", "»", "”", "’",
    "。", "、", "，", "．", "！", "？", "：", "；", "」", "』", "）", "】", "〉", "》", "〕",
  ]

  /// Whether a character belongs to a script written without spaces between words: Han
  /// ideographs, kana, and the CJK punctuation and full-width forms written with them.
  static func isUnspaced(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first else { return false }
    switch scalar.value {
    case 0x3000...0x303F,  // CJK symbols and punctuation
      0x3040...0x309F,  // Hiragana
      0x30A0...0x30FF,  // Katakana
      0x31F0...0x31FF,  // Katakana phonetic extensions
      0x3400...0x4DBF,  // CJK unified ideographs, extension A
      0x4E00...0x9FFF,  // CJK unified ideographs
      0xF900...0xFAFF,  // CJK compatibility ideographs
      0xFF00...0xFF60,  // Full-width forms
      0xFF61...0xFF9F,  // Half-width katakana and punctuation
      0x20000...0x3FFFF:  // CJK unified ideographs, supplementary planes
      return true
    default:
      return false
    }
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
