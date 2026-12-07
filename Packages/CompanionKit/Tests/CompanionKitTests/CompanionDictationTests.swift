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
    let opened = dictation.didStartListening(attempt: 1)
    #expect(opened)
    #expect(dictation.phase == .listening)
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
    let late = dictation.hear("late", isFinal: true, attempt: 1)
    #expect(late == nil)
  }

  @Test("Volatile results are replaced, final ones kept, in the draft as they come")
  func progressive() {
    var dictation = listening(draft: "")
    let volatile = dictation.hear("Hello wor", isFinal: false, attempt: 1)
    #expect(volatile?.draft == "Hello wor")
    let final = dictation.hear("Hello world.", isFinal: true, attempt: 1)
    #expect(final?.draft == "Hello world.")
    let next = dictation.hear(" How are", isFinal: false, attempt: 1)
    #expect(next?.draft == "Hello world. How are")
    let edit = dictation.hear(" How are you?", isFinal: true, attempt: 1)
    #expect(edit == DictationEdit(draft: "Hello world. How are you?", cursor: 25))
  }

  @Test("The text goes at the cursor, spaced from what is around it, which stays")
  func atCursor() {
    var dictation = listening(draft: "Fix the bug, then run tests", cursor: 11)
    let edit = dictation.hear("in the parser", isFinal: true, attempt: 1)
    #expect(edit?.draft == "Fix the bug in the parser, then run tests")
    #expect(edit?.cursor == "Fix the bug in the parser".utf16.count)

    var atEnd = listening(draft: "Look at this.", cursor: nil)
    let appended = atEnd.hear("Then fix it.", isFinal: true, attempt: 1)
    #expect(appended?.draft == "Look at this. Then fix it.")

    var beforeSpace = listening(draft: "Hello world", cursor: 5)
    let between = beforeSpace.hear("dear", isFinal: true, attempt: 1)
    #expect(between?.draft == "Hello dear world")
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
    var dictation = listening(draft: "")
    let edit = dictation.hear("Hello", isFinal: false, attempt: 1)
    let own = dictation.draftChanged(edit?.draft ?? "")
    #expect(own == .none)
    #expect(dictation.phase == .listening)
    let typed = dictation.draftChanged("Hello!")
    #expect(typed == .cancel)
    #expect(dictation.phase == .idle)
    let late = dictation.hear("Hello there", isFinal: true, attempt: 1)
    #expect(late == nil)
  }

  @Test("Leaving the conversation releases the microphone; a problem is said until dismissed")
  func releaseAndProblems() {
    var dictation = listening(draft: "")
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

  private func listening(draft: String, cursor: Int? = nil) -> CompanionDictation {
    var dictation = CompanionDictation()
    _ = dictation.toggle(draft: draft, cursor: cursor)
    _ = dictation.didStartListening(attempt: 1)
    return dictation
  }
}
