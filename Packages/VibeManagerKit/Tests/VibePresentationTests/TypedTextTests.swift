import Testing

@testable import VibePresentation

/// The text of a field whose changes are told late, as WinUI's are (#497).
@Suite struct TypedTextTests {
  @Test("Letters typed and not told yet stay in the field")
  func lettersNotToldYet() {
    var typed = TypedText()
    let told = typed.hear("Bac", model: "")
    #expect(told == "Bac")
    let shown = typed.shown(field: "Background", model: "Bac")
    #expect(shown == "Background")
    #expect(typed.isAhead(field: "Background", model: "Bac"))
    let rest = typed.hear("Background", model: "Bac")
    #expect(rest == "Background")
    #expect(!typed.isAhead(field: "Background", model: "Background"))
  }

  @Test("The model's text takes the place of a text it was told")
  func modelChanges() {
    var typed = TypedText()
    // Asked twice for one layout, before the field is written.
    let asked = [
      typed.shown(field: "", model: "Template"), typed.shown(field: "", model: "Template"),
    ]
    #expect(asked == ["Template", "Template"])
    // Written, then changed again before any other layout.
    let changed = [
      typed.shown(field: "Template", model: "Other"),
      typed.shown(field: "Template", model: "Other"),
    ]
    #expect(changed == ["Other", "Other"])
    #expect(!typed.isAhead(field: "Template", model: "Other"))
    let told = typed.hear("Other", model: "Other")
    #expect(told == nil)
    let emptied = typed.shown(field: "Other", model: "")
    #expect(emptied.isEmpty)
  }

  @Test("Read before a key that sends, a text is told once")
  func toldOnce() {
    var typed = TypedText()
    let told = [
      typed.hear("Fix", model: ""), typed.hear("Fix it", model: "Fix"),
      typed.hear("Fix it", model: "Fix it"),
    ]
    #expect(told == ["Fix", "Fix it", nil])
  }

  @Test("A message sent does not come back with the letter typed after it")
  func typedAfterSending() {
    var typed = TypedText()
    _ = typed.hear("Fix it", model: "")
    // Sent: the model is emptied, the field not yet, and a letter comes.
    let shown = [
      typed.shown(field: "Fix itN", model: ""), typed.shown(field: "Fix itN", model: ""),
    ]
    #expect(shown == ["N", "N"])
    let told = typed.hear("Fix itN", model: "")
    #expect(told == "N")
    let next = typed.shown(field: "Fix itN", model: "N")
    #expect(next == "N")
  }

  @Test("The text sent, pasted again in the field emptied since, is told whole")
  func pastedAgainAfterSending() {
    var typed = TypedText()
    _ = typed.hear("Fix it", model: "")
    let emptied = typed.shown(field: "Fix it", model: "")
    #expect(emptied.isEmpty)
    let told = typed.hear("Fix it, but darker", model: "")
    #expect(told == "Fix it, but darker")
  }

  @Test("Lines ended as WinUI ends them are the same text")
  func lineBreaks() {
    var typed = TypedText()
    let shown = typed.shown(field: "a\rb", model: "a\nb")
    #expect(shown == "a\rb")
    #expect(!typed.isAhead(field: "a\rb", model: "a\nb"))
    #expect(typed.isAhead(field: "a\rbc", model: "a\nb"))
    let told = typed.hear("a\rbc", model: "a\nb")
    #expect(told == "a\nbc")
    // Told, it is the model's: the field is left as it is, and its caret with it.
    let again = typed.shown(field: "a\rbc", model: "a\nbc")
    #expect(again == "a\rbc")
  }
}
