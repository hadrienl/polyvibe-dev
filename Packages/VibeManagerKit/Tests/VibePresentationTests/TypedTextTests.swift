import Testing

@testable import VibePresentation

/// The text of a field whose changes are told late, as WinUI's are (#497).
@Suite struct TypedTextTests {
  @Test("Letters typed and not told yet stay in the field")
  func lettersNotToldYet() {
    var typed = TypedText()
    #expect(typed.hear("Bac"))
    #expect(typed.shown(field: "Background", model: "Bac") == "Background")
    #expect(typed.isAhead(field: "Background", model: "Bac"))
    #expect(typed.hear("Background"))
    #expect(typed.shown(field: "Background", model: "Background") == "Background")
  }

  @Test("The model's text takes the place of a text it was told")
  func modelChanges() {
    var typed = TypedText()
    // Asked twice for one layout, before the field is written.
    #expect(typed.shown(field: "", model: "Template") == "Template")
    #expect(typed.shown(field: "", model: "Template") == "Template")
    // Written, then changed again before any other layout.
    #expect(typed.shown(field: "Template", model: "Other") == "Other")
    #expect(!typed.hear("Other"))
    #expect(typed.shown(field: "Other", model: "") == "")
  }

  @Test("Read before a key that sends, a text is told once")
  func toldOnce() {
    var typed = TypedText()
    #expect(typed.hear("Fix"))
    #expect(typed.hear("Fix it"))
    #expect(!typed.hear("Fix it"))
  }

  @Test("Lines ended as WinUI ends them are the same text")
  func lineBreaks() {
    var typed = TypedText()
    #expect(typed.shown(field: "a\rb", model: "a\nb") == "a\rb")
    #expect(!typed.isAhead(field: "a\rb", model: "a\nb"))
    #expect(typed.isAhead(field: "a\rbc", model: "a\nb"))
  }
}
