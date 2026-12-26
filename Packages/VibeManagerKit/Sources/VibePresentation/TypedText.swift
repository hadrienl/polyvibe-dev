import VibeDomain

/// What a field of the window shows, between its own text and the model's (#497).
///
/// WinUI tells what is typed after a moment. A layout made meanwhile puts the model's text back in
/// the field: "Background", typed fast, became "Bac". The field's own text wins as long as it holds
/// something typed that the model was not told; otherwise the model's does.
public struct TypedText {
  /// What the field held when it last agreed with the model, or was last heard.
  private var heard = ""
  /// The model's text, given to the field to show since.
  private var given: String?

  public init() {}

  /// Whether `field` holds something typed that the model, at `model`, was not told.
  public func isAhead(field: String, model: String) -> Bool {
    let field = Self.lines(field)
    return field != Self.lines(model) && field != heard && field != given
  }

  /// What the field is to show. Its own text when both say the same, whatever ends their lines:
  /// written again, it would move the caret.
  public mutating func shown(field: String, model: String) -> String {
    if isAhead(field: field, model: model) { return sinceEmptied(field, model: model) ?? field }
    let text = Self.lines(model)
    guard Self.lines(field) == text else {
      // The one given before is in the field, never told: asked again before the field is written,
      // it would pass for something typed.
      if Self.lines(field) == given { heard = Self.lines(field) }
      given = text
      return model
    }
    heard = text
    given = nil
    return field
  }

  /// `text` is what the field says it holds. Gives back what the model, at `model`, is to be told:
  /// nil when that is nothing new, read from the field before it said so, or the model's own text
  /// come back. Its lines end as the model's do: "\r" would go to the agents and into the files.
  public mutating func hear(_ text: String, model: String) -> String? {
    let lines = Self.lines(text)
    defer {
      heard = lines
      given = nil
    }
    guard lines != given ?? heard else { return nil }
    return sinceEmptied(text, model: model) ?? lines
  }

  /// What was typed after a text the model has emptied since, a message sent: that text is not to
  /// come back with the letter that follows it. Nil when nothing was emptied under the letters.
  private func sinceEmptied(_ field: String, model: String) -> String? {
    let field = Self.lines(field)
    // Emptied in the field too: the same words come again are typed, or pasted.
    guard given != "", model.isEmpty, !heard.isEmpty, field.hasPrefix(heard) else { return nil }
    return String(field.dropFirst(heard.count))
  }

  /// WinUI ends the lines of a field with "\r".
  private static func lines(_ text: String) -> String { PromptText.normalizingLineBreaks(text) }
}
