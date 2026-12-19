#if os(Linux) || os(Windows)
  import Foundation
  import VibeDomain
  import VibePersistence

  /// What the application says of a launch, for the interface proof's runs (#493):
  /// `POLYVIBE_SHELL_REPORT=<file>` has it write the sessions it shows, the one selected, the one
  /// the layout's store held at launch, the window's frame restored then kept, and the launches
  /// that reached it. Nothing is written without the variable, and nothing the user typed is:
  /// names of sessions only.
  @MainActor
  final class ShellReport {
    private struct Content: Encodable {
      var loaded = false
      var sessions: [String] = []
      var selected: String?
      var selectedStatus: String?
      var storedSelectionAtLaunch: String?
      var restoredFrame: WindowFrame?
      var savedFrame: WindowFrame?
      /// Set once the models have stopped, the window closed: the quit went the whole way.
      var shutDown = false
      var keptAgentsRunning: Bool?
      /// Launches on the same data that reached this one (Linux; on Windows the second launch
      /// brings the window forward itself).
      var activations = 0
      /// The main thread's COM apartment once the window is attached (Windows, #756).
      var apartment: String?
    }

    private let url: URL
    private var content = Content()

    init?(environment: [String: String]) {
      guard let path = environment["POLYVIBE_SHELL_REPORT"], !path.isEmpty else { return nil }
      url = URL(fileURLWithPath: path)
    }

    /// `shown` is what the sidebar lists: the sessions reported are those, not the model's.
    func loaded(
      sessions: [WorkSession], shown: [SessionID], selected: SessionID?, stored: SessionID?,
      restoredFrame: WindowFrame?
    ) {
      func name(_ id: SessionID?) -> String? {
        id.flatMap { id in sessions.first { $0.id == id }?.name }
      }
      content.loaded = true
      content.sessions = shown.compactMap { name($0) }
      content.selected = name(selected)
      content.storedSelectionAtLaunch = name(stored)
      content.restoredFrame = restoredFrame
      write()
    }

    func started(apartment: String?) {
      content.apartment = apartment
      write()
    }

    /// The session selected since the launch, by its name, and its status: what a shortcut
    /// changed.
    func selected(_ name: String?, status: String?) {
      content.selected = name
      content.selectedStatus = status
      write()
    }

    func activated() {
      content.activations += 1
      write()
    }

    func closed(savedFrame: WindowFrame?) {
      content.savedFrame = savedFrame
      write()
    }

    func shutDown(keepingAgentsRunning: Bool) {
      content.shutDown = true
      content.keptAgentsRunning = keepingAgentsRunning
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
