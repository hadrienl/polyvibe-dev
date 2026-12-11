#if os(Linux) || os(Windows)
  import Foundation
  import VibeDomain
  import VibePersistence

  /// What the application says of a launch, for the interface proof's runs (#493):
  /// `POLYVIBE_SHELL_REPORT=<file>` has it write the sessions it shows, the one selected, the one
  /// the layout's store held at launch, and the window's frame restored then kept. Nothing is
  /// written without the variable, and nothing the user typed is: names of sessions only.
  @MainActor
  final class ShellReport {
    private struct Content: Encodable {
      var loaded = false
      var sessions: [String] = []
      var selected: String?
      var storedSelectionAtLaunch: String?
      var restoredFrame: WindowFrame?
      var savedFrame: WindowFrame?
    }

    private let url: URL
    private var content = Content()

    init?(environment: [String: String]) {
      guard let path = environment["POLYVIBE_SHELL_REPORT"], !path.isEmpty else { return nil }
      url = URL(fileURLWithPath: path)
    }

    func loaded(
      sessions: [WorkSession], selected: SessionID?, stored: SessionID?,
      restoredFrame: WindowFrame?
    ) {
      func name(_ id: SessionID?) -> String? {
        id.flatMap { id in sessions.first { $0.id == id }?.name }
      }
      content.loaded = true
      content.sessions = sessions.map(\.name)
      content.selected = name(selected)
      content.storedSelectionAtLaunch = name(stored)
      content.restoredFrame = restoredFrame
      write()
    }

    func closed(savedFrame: WindowFrame) {
      content.savedFrame = savedFrame
      write()
    }

    private func write() {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      guard let data = try? encoder.encode(content) else { return }
      try? data.write(to: url)
    }
  }
#endif
