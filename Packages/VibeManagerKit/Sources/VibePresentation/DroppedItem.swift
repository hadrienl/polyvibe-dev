import Foundation

/// One element of a drop, as read from the pasteboard (#42).
package enum DroppedItem: Equatable, Sendable {
  /// A file or a folder on disk. `isTemporary` when it lives in a temporary folder that will not
  /// outlive the drop — a floating screenshot — and has to be kept.
  case file(URL, isTemporary: Bool)
  /// An image with no file of its own: dragged out of a web page, copied bytes.
  case data(Data, suggestedName: String)
  /// A file received for the drop — a promise kept by Mail or Photos — staged where it will be
  /// deleted once kept.
  case staged(URL, suggestedName: String)
  /// Selected text, or a web address.
  case text(String)
}
