import Foundation

/// What the symbols of the catalogue are called, for VoiceOver, their help tags and the archive
/// rules: an SF Symbol's own name says nothing to a person.
package enum SessionSymbolName {
  /// Its name; for a symbol added in the Settings (#199), what the system says of it.
  @MainActor
  package static func label(
    for symbol: String, describing: @MainActor (String) -> String
  ) -> LocalizedStringResource {
    switch symbol {
    case "terminal":
      LocalizedStringResource("Terminal", bundle: .module, comment: "A session's symbol.")
    case "wrench.and.screwdriver":
      LocalizedStringResource("Tools", bundle: .module, comment: "A session's symbol.")
    case "doc.text":
      LocalizedStringResource("Document", bundle: .module, comment: "A session's symbol.")
    case "bolt":
      LocalizedStringResource("Lightning", bundle: .module, comment: "A session's symbol.")
    case "ladybug":
      LocalizedStringResource("Bug", bundle: .module, comment: "A session's symbol.")
    case "flask":
      LocalizedStringResource("Flask", bundle: .module, comment: "A session's symbol.")
    case "shippingbox":
      LocalizedStringResource("Package", bundle: .module, comment: "A session's symbol.")
    case "point.3.connected.trianglepath.dotted":
      LocalizedStringResource("Network", bundle: .module, comment: "A session's symbol.")
    default:
      // Added in the Settings (#199): what macOS itself says of it, else its SF name as words.
      LocalizedStringResource(stringLiteral: describing(symbol))
    }
  }
}
