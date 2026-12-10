import Foundation

/// Reveals and opens what a session's notes link to (#186).
@MainActor
package protocol FileOpening: AnyObject {
  func reveal(_ url: URL)
  /// Opens `url` with its default application. False when the system refused.
  func open(_ url: URL) async -> Bool
}
