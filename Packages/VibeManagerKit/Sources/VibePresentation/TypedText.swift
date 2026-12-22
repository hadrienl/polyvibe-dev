import VibeDomain

/// What a field of the window shows, between its own text and the model's (#497).
///
/// WinUI tells what is typed after a moment. A layout made meanwhile puts the model's text back in
/// the field: "Background", typed fast, became "Bac". The field's own text wins as long as it holds
/// something typed that the model was not told; otherwise the model's does.
package struct TypedText {
  /// What the field held when it last agreed with the model, or was last heard.
  private var heard = ""
  /// The model's text, given to the field to show since.
  private var given: String?

  package init() {}

  /// Whether `field` holds something typed that the model, at `model`, was not told.
  package func isAhead(field: String, model: String) -> Bool {
    let field = Self.lines(field)
    return field != Self.lines(model) && field != heard && field != given
  }

  /// What the field is to show. Its own text when both say the same, whatever ends their lines:
  /// written again, it would move the caret.
  package mutating func shown(field: String, model: String) -> String {
    if isAhead(field: field, model: model) { return field }
    let text = Self.lines(model)
    guard Self.lines(field) == text else {
      given = text
      return model
    }
    heard = text
    given = nil
    return field
  }

  /// `text` is what the field says it holds. False when that is nothing new: read from the field
  /// before it said so, or the model's own text come back.
  package mutating func hear(_ text: String) -> Bool {
    let text = Self.lines(text)
    defer {
      heard = text
      given = nil
    }
    return text != given ?? heard
  }

  /// WinUI ends the lines of a field with "\r".
  private static func lines(_ text: String) -> String { PromptText.normalizingLineBreaks(text) }
}
