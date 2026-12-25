import Foundation
import Testing
import VibeApplication

@testable import VibeAgents

/// Questions as Claude Code 2.1.351 draws them, captured in a pseudo-terminal of 100 columns:
/// tabs with no box, a tick after the header of each question answered, and no "Chat about this".
enum NamedTabsScreens {
  static let rule = String(repeating: "─", count: 100)
  static let footer = "  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel"

  static func single(tabs: String, question: String, first: String, second: String) -> String {
    """
    \(rule)
    \(tabs)

      \(question)
      ❯ 1. \(first)
           Sa description
        2. \(second)
           Sa description
        3. Type something else

    \(footer)
    """
  }

  static let colour = single(
    tabs: "  Ask  Color   Pets   Size   Submit", question: "Pick a color?", first: "Red",
    second: "Blue")

  static func pets(tabs: String, cat: String = " ") -> String {
    """
    \(rule)
    \(tabs)

      Which pets?
      ❯ 1. [\(cat)] Cat
               Un chat
        2. [ ] Dog
               Un chien
        3. [ ] Type something else
           Next

      ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel
    """
  }

  static let size = single(
    tabs: "  Ask  Color ✔   Pets ✔   Size   Submit", question: "Pick a size?", first: "Small",
    second: "Large")

  static let review = """
    \(rule)
      Ask  Color ✔   Pets ✔   Size ✔   Submit

      Color:  Blue
      Pets:   Cat, Dog
      Size:   Small

      ❯ 1. Submit answers
        2. Cancel

    \(footer)
    """

  /// One question of several choices: no tab, no review, `Submit` under its boxes.
  static func onlyPets(cat: String = " ", dog: String = " ", submitPointed: Bool = false)
    -> String
  {
    """
    \(rule)
      Ask · Pets

      Which pets?
      \(submitPointed ? " " : "❯") 1. [\(cat)] Cat
               Un chat
        2. [\(dog)] Dog
               Un chien
        3. [ ] Type something else
      \(submitPointed ? "❯" : " ")    Submit

      ↑/↓ to navigate · \(submitPointed ? "enter to confirm" : "space to toggle") · esc to cancel
    """
  }
}

@Suite("Several questions are answered as Claude Code 2.1.351 draws them")
struct NamedQuestionTabsTests {
  typealias Screens = NamedTabsScreens
  let keymap = ClaudeCodeAnswerKeymap()
  let questions = AgentRequestContent.questions([
    AgentQuestion(
      header: "Color", text: "Pick a color?", options: [.init(label: "Red"), .init(label: "Blue")]),
    AgentQuestion(
      header: "Pets", text: "Which pets?", options: [.init(label: "Cat"), .init(label: "Dog")],
      allowsMultipleChoices: true),
    AgentQuestion(
      header: "Size", text: "Pick a size?", options: [.init(label: "Small"), .init(label: "Large")]),
  ])
  let answer = AgentAnswer.answers([.option(1), .options([0, 1]), .option(0)])
  let pets = AgentRequestContent.questions([
    AgentQuestion(
      header: "Pets", text: "Which pets?", options: [.init(label: "Cat"), .init(label: "Dog")],
      allowsMultipleChoices: true)
  ])
  let one = Array("1".utf8)
  let two = Array("2".utf8)

  func screen(_ text: String) -> AgentDialogScreen? {
    AgentDialogScreen(screen: text)
  }

  @Test("A tick after a tab's header says its question has an answer")
  func tabs() {
    #expect(screen(Screens.colour)?.questionTabs == [false, false, false])
    #expect(
      screen(Screens.pets(tabs: "  Ask  Color ✔   Pets   Size   Submit"))?.questionTabs
        == [true, false, false])
    #expect(screen(Screens.size)?.questionTabs == [true, true, false])
    #expect(screen(Screens.review)?.questionTabs == [true, true, true])
    // One question draws its header and no tab.
    #expect(screen(Screens.onlyPets())?.questionTabs == nil)
  }

  @Test("Headers of several words, and tabs wrapped by a narrow terminal, are still read")
  func wrappedTabs() {
    // Captured at 40 columns: the tabs wrap whole, none is shortened.
    let narrow = Screens.single(
      tabs: "  Ask  Prerelease ✔   Hotfixbranch ✔\n   Texte autor.   Immédiat ?   Submit",
      question: "Which branch three?", first: "Main", second: "Release")
    #expect(screen(narrow)?.questionTabs == [true, true, false, false])
    // The words above the rule are never tabs.
    let above = "  Ask  Color ✔   Submit\n" + Screens.colour
    #expect(screen(above)?.questionTabs == [false, false, false])
  }

  @Test("The keys left run from the question drawn, or from the review")
  func keysLeft() {
    func left(_ text: String) -> [[UInt8]]? {
      keymap.keystrokesLeft(for: answer, to: questions, screen: screen(text))
    }
    let all = [two, one, two, TerminalKeys.rightArrow, one, one]
    #expect(keymap.keystrokes(for: answer, to: questions, screen: screen(Screens.colour)) == all)
    #expect(left(Screens.colour) == all)
    #expect(
      left(Screens.pets(tabs: "  Ask  Color ✔   Pets   Size   Submit"))
        == [one, two, TerminalKeys.rightArrow, one, one])
    #expect(left(Screens.size) == [one, one])
    #expect(left(Screens.review) == [one])
  }

  @Test("A question answered in the terminal, or a box ticked there, leaves nothing to type")
  func touched() {
    // A box ticked ticks its tab at once.
    let ticked = Screens.pets(tabs: "  Ask  Color ✔   Pets ✔   Size   Submit", cat: "✔")
    #expect(keymap.keystrokesLeft(for: answer, to: questions, screen: screen(ticked)) == nil)
    let second = Screens.pets(tabs: "  Ask  Color ✔   Pets   Size   Submit")
    #expect(keymap.keystrokes(for: answer, to: questions, screen: screen(second)) == nil)
  }

  @Test("One question of several choices is sent by Return once its Submit is pointed at")
  func singleMultipleChoice() {
    let both = AgentAnswer.answers([.options([0, 1])])
    let keys = [one, two, TerminalKeys.rightArrow, TerminalKeys.enter]
    #expect(keymap.keystrokes(for: both, to: pets, screen: screen(Screens.onlyPets())) == keys)
    #expect(keymap.rereadsScreen(beforeStep: 3, of: both, to: pets))
    func left(_ text: String) -> [[UInt8]]? {
      keymap.keystrokesLeft(for: both, to: pets, screen: screen(text))
    }
    let pointed = Screens.onlyPets(cat: "✔", dog: "✔", submitPointed: true)
    #expect(screen(pointed)?.isSubmitPointed == true)
    #expect(left(pointed) == [TerminalKeys.enter])
    // Other boxes than the answer's: Return would send those.
    #expect(left(Screens.onlyPets(cat: "✔", submitPointed: true)) == nil)
    // The right arrow not read yet: Return would tick the option pointed at.
    #expect(left(Screens.onlyPets(cat: "✔", dog: "✔")) == nil)
    // A first answer from outside never starts on a dialog someone is already in.
    #expect(keymap.keystrokes(for: both, to: pets, screen: screen(pointed)) == nil)
  }
}
