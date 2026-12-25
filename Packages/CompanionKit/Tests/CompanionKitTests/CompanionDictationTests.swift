import CompanionCore
import Foundation
import Testing

@Suite("Dictation in the companion's composer (#701)")
struct CompanionDictationTests {
  @Test("A dictation goes through its phases, and the second tap finishes it")
  func phases() {
    var dictation = CompanionDictation()
    let first = dictation.toggle(draft: "", cursor: nil)
    #expect(first == .start(attempt: 1))
    #expect(dictation.phase == .preparing)
    dictation.downloading(0.4, attempt: 1)
    #expect(dictation.download == 0.4)
    let opened = dictation.didStartListening(attempt: 1)
    #expect(opened)
    #expect(dictation.phase == .listening)
    #expect(dictation.download == nil)
    let second = dictation.toggle(draft: "", cursor: nil)
    #expect(second == .finish)
    #expect(dictation.phase == .finishing)
    dictation.didFinish(attempt: 1)
    #expect(dictation.phase == .idle)
    let next = dictation.toggle(draft: "", cursor: nil)
    #expect(next == .start(attempt: 2))
  }

  @Test("A tap while it prepares cancels it, and the microphone opened late is closed")
  func cancelWhilePreparing() {
    var dictation = CompanionDictation()
    _ = dictation.toggle(draft: "", cursor: nil)
    let cancel = dictation.toggle(draft: "", cursor: nil)
    #expect(cancel == .cancel)
    #expect(dictation.phase == .idle)
    let opened = dictation.didStartListening(attempt: 1)
    #expect(!opened)
    let late = dictation.hear("late", isFinal: true, attempt: 1, draft: "")
    #expect(late == .unchanged)
  }

  @Test("A tap while the last words are recognized stops at once")
  func toggleWhileFinishing() {
    var dictation = Listening(draft: "")
    _ = dictation.hear("Hello", isFinal: false)
    _ = dictation.state.toggle(draft: dictation.draft, cursor: nil)
    #expect(dictation.state.phase == .finishing)
    let stop = dictation.state.toggle(draft: dictation.draft, cursor: nil)
    #expect(stop == .cancel)
    #expect(dictation.state.phase == .idle)
  }

  @Test("The last words recognized after the second tap still reach the draft")
  func hearWhileFinishing() {
    var dictation = Listening(draft: "")
    _ = dictation.hear("Hello wor", isFinal: false)
    _ = dictation.state.toggle(draft: dictation.draft, cursor: nil)
    let last = dictation.hear("Hello world.", isFinal: true)
    #expect(last == .edit(DictationEdit(draft: "Hello world.", cursor: 12)))
  }

  @Test("Volatile results are replaced, final ones kept, in the draft as they come")
  func progressive() {
    var dictation = Listening(draft: "")
    let volatile = dictation.hear("Hello wor", isFinal: false)
    #expect(volatile == .edit(edit("Hello wor")))
    let final = dictation.hear("Hello world.", isFinal: true)
    #expect(final == .edit(edit("Hello world.")))
    let next = dictation.hear(" How are", isFinal: false)
    #expect(next == .edit(edit("Hello world. How are")))
    let last = dictation.hear(" How are you?", isFinal: true)
    #expect(last == .edit(DictationEdit(draft: "Hello world. How are you?", cursor: 25)))
    let same = dictation.hear("", isFinal: false)
    #expect(same == .unchanged)
  }

  @Test("The text goes at the cursor, spaced from what is around it, which stays")
  func atCursor() {
    var middle = Listening(draft: "Fix the bug, then run tests", cursor: 11)
    let inserted = middle.hear("in the parser", isFinal: true)
    #expect(
      inserted
        == .edit(
          DictationEdit(
            draft: "Fix the bug in the parser, then run tests",
            cursor: "Fix the bug in the parser".utf16.count)))

    var atEnd = Listening(draft: "Look at this.")
    _ = atEnd.hear("Then fix it.", isFinal: true)
    #expect(atEnd.draft == "Look at this. Then fix it.")

    var beforeSpace = Listening(draft: "Hello world", cursor: 5)
    _ = beforeSpace.hear("dear", isFinal: true)
    #expect(beforeSpace.draft == "Hello dear world")
  }

  @Test("Segments keep the recognition's spacing; a space is added only between spaced words")
  func segments() {
    var english = Listening(draft: "")
    _ = english.hear("First sentence.", isFinal: true)
    _ = english.hear("Second one", isFinal: true)
    _ = english.hear(", then more", isFinal: true)
    #expect(english.draft == "First sentence. Second one, then more")
  }

  @Test("Chinese and Japanese get no space between their segments, nor around the cursor")
  func unspacedScripts() {
    var japanese = Listening(draft: "これは")
    _ = japanese.hear("テストです。", isFinal: true)
    _ = japanese.hear("明日送ります", isFinal: true)
    #expect(japanese.draft == "これはテストです。明日送ります")

    var chinese = Listening(draft: "请修复，然后测试", cursor: 3)
    _ = chinese.hear("解析器", isFinal: true)
    #expect(chinese.draft == "请修复解析器，然后测试")

    var mixed = Listening(draft: "Run")
    _ = mixed.hear("テスト", isFinal: true)
    #expect(mixed.draft == "Runテスト")

    var closing = Listening(draft: "", cursor: nil)
    _ = closing.hear("「はい", isFinal: true)
    _ = closing.hear("」と言った", isFinal: true)
    #expect(closing.draft == "「はい」と言った")
  }

  @Test("Korean keeps the spaces between its words")
  func korean() {
    var korean = Listening(draft: "버그를")
    _ = korean.hear("고쳐 주세요.", isFinal: true)
    _ = korean.hear(" 테스트도", isFinal: true)
    _ = korean.hear("실행하세요", isFinal: true)
    #expect(korean.draft == "버그를 고쳐 주세요. 테스트도 실행하세요")
  }

  @Test("A cursor inside a character or past the end is taken as a whole character")
  func cursorBounds() {
    let emoji = "Go 🐘"
    let inside = DictationInsertion(draft: emoji, cursor: emoji.utf16.count - 1)
    #expect(inside.before == "Go ")
    #expect(inside.after == "🐘")
    let past = DictationInsertion(draft: emoji, cursor: 99)
    #expect(past.before == emoji)
    #expect(past.after.isEmpty)
    let negative = DictationInsertion(draft: emoji, cursor: -4)
    #expect(negative.before.isEmpty)
  }

  @Test("Typing during a dictation stops it, what it wrote kept; its own writes do not")
  func userTyped() {
    var dictation = Listening(draft: "")
    _ = dictation.hear("Hello", isFinal: false)
    let own = dictation.state.draftChanged(dictation.draft)
    #expect(own == .none)
    #expect(dictation.state.phase == .listening)
    let typed = dictation.state.draftChanged("Hello!")
    #expect(typed == .cancel)
    #expect(dictation.state.phase == .idle)
    let late = dictation.state.hear("Hello there", isFinal: true, attempt: 1, draft: "Hello!")
    #expect(late == .unchanged)
  }

  @Test("A keystroke not yet seen when a result arrives is never written over")
  func keystrokeBeforeResult() {
    var dictation = Listening(draft: "")
    _ = dictation.hear("Hello", isFinal: false)
    let result = dictation.state.hear("Hello there", isFinal: true, attempt: 1, draft: "Hello!")
    #expect(result == .stopped)
    #expect(dictation.state.phase == .idle)
  }

  @Test("Typing while it prepares cancels it")
  func typedWhilePreparing() {
    var dictation = CompanionDictation()
    _ = dictation.toggle(draft: "Hi", cursor: nil)
    let typed = dictation.draftChanged("Hi!")
    #expect(typed == .cancel)
    #expect(dictation.phase == .idle)
    let opened = dictation.didStartListening(attempt: 1)
    #expect(!opened)
  }

  @Test("A failure while listening keeps what was written and says the problem")
  func failWhileListening() {
    var dictation = Listening(draft: "Note:")
    _ = dictation.hear("check the logs", isFinal: true)
    let failed = dictation.state.fail(.failed, attempt: 1)
    #expect(failed)
    #expect(dictation.state.problem == .failed)
    #expect(dictation.state.phase == .idle)
    #expect(dictation.draft == "Note: check the logs")
  }

  @Test("An interruption finishes what was heard, or says the microphone was lost")
  func interruptions() {
    var heard = Listening(draft: "")
    _ = heard.hear("Hello", isFinal: false)
    let finish = heard.state.interrupt(attempt: 1)
    #expect(finish == .finish)
    #expect(heard.state.phase == .finishing)
    #expect(heard.state.problem == nil)

    var silent = Listening(draft: "")
    let cancel = silent.state.interrupt(attempt: 1)
    #expect(cancel == .cancel)
    #expect(silent.state.problem == .microphoneUnavailable)

    var stale = Listening(draft: "")
    let none = stale.state.interrupt(attempt: 7)
    #expect(none == .none)
    #expect(stale.state.phase == .listening)
  }

  @Test("Leaving the conversation releases the microphone; a problem is said until dismissed")
  func releaseAndProblems() {
    var dictation = Listening(draft: "").state
    let released = dictation.release()
    #expect(released == .cancel)
    let again = dictation.release()
    #expect(again == .none)
    let stale = dictation.fail(.failed, attempt: 1)
    #expect(!stale)
    #expect(dictation.problem == nil)

    _ = dictation.toggle(draft: "", cursor: nil)
    let denied = dictation.fail(.microphoneDenied, attempt: 2)
    #expect(denied)
    #expect(dictation.phase == .idle)
    #expect(dictation.problem == .microphoneDenied)
    dictation.dismissProblem()
    #expect(dictation.problem == nil)
  }

  @Test("The device's language is chosen, else the next of the user's that is supported")
  func language() {
    let supported = ["en-US", "en-GB", "fr-FR", "fr-CA", "zh-CN", "zh-TW"].map(Locale.init)
    func choose(_ preferred: [String]) -> String? {
      DictationLanguage.choose(preferred: preferred.map(Locale.init), supported: supported)?
        .identifier(.bcp47)
    }
    #expect(choose(["fr-CA", "en-US"]) == "fr-CA")
    #expect(choose(["fr-BE"]) == "fr-FR")
    #expect(choose(["en-GB"]) == "en-GB")
    #expect(choose(["eu-ES", "en-US"]) == "en-US")
    #expect(choose(["zh-Hant-HK"]) == "zh-TW")
    #expect(choose(["zh-Hans"]) == "zh-CN")
    #expect(choose(["eu-ES"]) == nil)
  }

  private func edit(_ draft: String) -> DictationEdit {
    DictationEdit(draft: draft, cursor: draft.utf16.count)
  }
}

/// A dictation listening in a draft, the draft following its edits as the text field would.
private struct Listening {
  var state = CompanionDictation()
  var draft: String

  init(draft: String, cursor: Int? = nil) {
    self.draft = draft
    _ = state.toggle(draft: draft, cursor: cursor)
    _ = state.didStartListening(attempt: 1)
  }

  mutating func hear(_ text: String, isFinal: Bool) -> CompanionDictation.Hearing {
    let hearing = state.hear(text, isFinal: isFinal, attempt: 1, draft: draft)
    if case .edit(let edit) = hearing { draft = edit.draft }
    return hearing
  }
}
