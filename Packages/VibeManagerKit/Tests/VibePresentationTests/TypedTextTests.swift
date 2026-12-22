import Testing

@testable import VibePresentation

/// The text of a field whose changes are told late, as WinUI's are (#497).
@Suite struct TypedTextTests {
  @Test("Letters typed and not told yet stay in the field")
  func lettersNotToldYet() {
    var typed = TypedText()
    let isNew = typed.hear("Bac")
    #expect(isNew)
    let shown = typed.shown(field: "Background", model: "Bac")
    #expect(shown == "Background")
    #expect(typed.isAhead(field: "Background", model: "Bac"))
    let restIsNew = typed.hear("Background")
    #expect(restIsNew)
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
    let changed = typed.shown(field: "Template", model: "Other")
    #expect(changed == "Other")
    let isNew = typed.hear("Other")
    #expect(!isNew)
    let emptied = typed.shown(field: "Other", model: "")
    #expect(emptied.isEmpty)
  }

  @Test("Read before a key that sends, a text is told once")
  func toldOnce() {
    var typed = TypedText()
    let told = [typed.hear("Fix"), typed.hear("Fix it"), typed.hear("Fix it")]
    #expect(told == [true, true, false])
  }

  @Test("Lines ended as WinUI ends them are the same text")
  func lineBreaks() {
    var typed = TypedText()
    let shown = typed.shown(field: "a\rb", model: "a\nb")
    #expect(shown == "a\rb")
    #expect(!typed.isAhead(field: "a\rb", model: "a\nb"))
    #expect(typed.isAhead(field: "a\rbc", model: "a\nb"))
  }
}
