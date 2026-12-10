import AppKit
import VibePresentation

/// `FileOpening` over `NSWorkspace`.
@MainActor
final class WorkspaceFileOpener: FileOpening {
  private let workspace = NSWorkspace.shared

  func reveal(_ url: URL) {
    workspace.activateFileViewerSelecting([url])
  }

  func open(_ url: URL) async -> Bool {
    // Opens outside: an address the caller checked first (notes: `NotesLinks`).
    workspace.open(url)
  }
}
