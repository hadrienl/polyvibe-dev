import AppKit
import Foundation
import VibeDomain
import VibePresentation

extension AppModelPlatform {
  /// The Mac's application (#492): AppKit's.
  @MainActor public static let mac = AppModelPlatform(
    activate: { NSApp?.activate() },
    presentError: { NSApp.presentError($0) },
    didBecomeActive: NSApplication.didBecomeActiveNotification,
    willResignActive: NSApplication.willResignActiveNotification,
    undoTextEditing: { redo in
      let responder = (NSApp.keyWindow ?? NSApp.mainWindow)?.firstResponder
      guard AppModel.isEditingText(responder) else { return false }
      let manager = responder?.undoManager
      if redo { manager?.redo() } else { manager?.undo() }
      return true
    })
}

extension AppModel {
  /// Whether the keyboard is in a text being edited: a field's editor, the notes.
  static func isEditingText(_ responder: NSResponder?) -> Bool {
    responder is NSText
  }

  /// A drop on the session, from its terminal, its conversation or its row of the sidebar, or on
  /// one of its side terminals.
  func deliverDrop(
    _ providers: [NSItemProvider], to id: SessionID, target: SessionDropTarget = .session
  ) async {
    guard !announceRefusal(for: id, target: target) else { return }
    let (items, unreadable) = await DropReader.read(providers)
    await deliver(items, unreadable: unreadable, to: id, target: target)
  }
}

extension SessionInCreation {
  public var icon: NSImage? { iconData.flatMap(NSImage.init(data:)) }
}
