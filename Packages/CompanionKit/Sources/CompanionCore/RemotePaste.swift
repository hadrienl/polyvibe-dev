import Foundation
import UniformTypeIdentifiers

/// What a paste in the phone's composer hands over (#728), one item of the clipboard at a time:
/// text goes in the field at the cursor, as it always did; an image or any other file joins the
/// next message, as one picked with "+" would.
public enum RemotePaste: Equatable, Sendable {
  case text
  /// Sent as a JPEG, as a photo is.
  case image
  /// Kept under its own extension, read as the type given.
  case file(typeIdentifier: String)

  /// What an item offered in `typeIdentifiers` — the clipboard's order, the richest first — is.
  /// Text wins over the rest, as a passage copied from a page also carries its images; then an
  /// image, which Safari copies with its address; a link alone pastes as its address.
  public init(typeIdentifiers: [String]) {
    let types = typeIdentifiers.compactMap { UTType($0) }
    if types.isEmpty || types.contains(where: { $0.conforms(to: .text) }) {
      self = .text
    } else if types.contains(where: { $0.conforms(to: .image) }) {
      self = .image
    } else if types.contains(where: { $0.conforms(to: .url) }) {
      self = .text
    } else if let file = types.first(where: { !$0.isDynamic && $0.conforms(to: .data) }) {
      self = .file(typeIdentifier: file.identifier)
    } else {
      self = .text
    }
  }

  /// The name of a pasted file: the one the clipboard suggests, given the extension of its type
  /// when it has none, else `fallback` with it.
  public static func fileName(suggested: String?, typeIdentifier: String, fallback: String)
    -> String
  {
    let base = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let name = base.isEmpty ? fallback : base
    guard (name as NSString).pathExtension.isEmpty,
      let pathExtension = UTType(typeIdentifier)?.preferredFilenameExtension
    else { return name }
    return "\(name).\(pathExtension)"
  }
}
