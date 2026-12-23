import Foundation

/// The state of a control outside the Mac, said in its name (#500): SwiftCrossUI gives its buttons
/// no state, where SwiftUI's traits say on the Mac that one is selected or unfolded. The sign drawn
/// beside its title, `✓` or `▸`, is not for a screen reader.
public enum SpokenState {
  public static func selected(_ name: String, _ isSelected: Bool) -> String {
    isSelected
      ? String(
        localized: "\(name), selected", bundle: .module,
        comment: "Screen reader: a choice that is the one made. %@ is the choice.") : name
  }

  public static func expanded(_ name: String, _ isExpanded: Bool) -> String {
    isExpanded
      ? String(
        localized: "\(name), expanded", bundle: .module,
        comment: "Screen reader: a heading whose content is shown. %@ is the heading.")
      : String(
        localized: "\(name), collapsed", bundle: .module,
        comment: "Screen reader: a heading whose content is folded. %@ is the heading.")
  }

  public static func decrease(_ name: String) -> String {
    String(
      localized: "Decrease: \(name)", bundle: .module,
      comment: "Screen reader: the − button of a number. %@ is what the number is.")
  }

  public static func increase(_ name: String) -> String {
    String(
      localized: "Increase: \(name)", bundle: .module,
      comment: "Screen reader: the + button of a number. %@ is what the number is.")
  }
}
