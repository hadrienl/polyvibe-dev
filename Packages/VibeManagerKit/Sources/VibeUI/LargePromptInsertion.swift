import Foundation
import VibeApplication
import VibeConversationUI

/// Keeps a pasted task out of TextKit and SwiftUI when laying it out would be expensive.
enum LargePromptInsertion {
  /// UTF-16 matches AppKit's text offsets and bounds work even for combining characters.
  static let threshold = LargePromptPolicy.threshold

  /// A refusal never falls back to inserting the text: the clipboard remains available to retry.
  static func accept(
    _ text: String, existing: String = "", replacing range: NSRange = NSRange(),
    attach: (String) throws -> Void, report: (any Error) -> Void
  ) -> Bool {
    guard LargePromptPolicy.shouldAttach(text, in: existing, replacing: range) else { return true }
    do {
      try attach(text)
    } catch {
      report(error)
    }
    return false
  }

  /// Uses the existing draft-drop staging area: creation moves it to durable session storage,
  /// while removing the chip or abandoning the draft removes its private folder.
  static func save(
    _ text: String, temporaryDirectory: URL = FileManager.default.temporaryDirectory
  ) throws -> URL {
    let folder =
      temporaryDirectory
      .appendingPathComponent(CreateSession.receivedDropsFolder, isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    do {
      let file = folder.appendingPathComponent("prompt.txt")
      try Data(text.utf8).write(to: file, options: [.atomic])
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      return file
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }
}
