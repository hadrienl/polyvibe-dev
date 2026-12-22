#if os(Linux) || os(Windows)
  import Foundation
  import VibePresentation

  /// Opt-in run of the inspector for the interface proof (#498), when `POLYVIBE_INSPECTOR_REPORT`
  /// names a file: the session's usage, a folder's, the notes under their button then in their
  /// window, then a quit right after a keystroke, each held a few seconds for a screenshot, and what was on screen written at each step.
  @MainActor
  enum InspectorProof {
    static func run(
      on screen: InspectorScreen, sidebar: SidebarPresentation,
      quit: @escaping @MainActor () -> Void
    ) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_INSPECTOR_REPORT"] else {
        return
      }
      let model = screen.inspector.model
      if model.selectedSessionID == nil { model.select(model.sessions.first?.id) }
      if model.sidebarMode != .byFolder { model.toggleGrouping() }
      let note = "Polyvibe 👋\nhttps://example.com/498"
      let steps: [(name: String, act: @MainActor () -> Void)] = [
        ("bar", {}),
        ("usage", { screen.toggleUsage() }),
        (
          "folder",
          {
            screen.toggleUsage()
            for line in sidebar.lines.map(\.id)
            where sidebar.menu(for: [line]).contains(where: { $0.command == .folderUsage }) {
              sidebar.perform(.folderUsage, on: [line])
              break
            }
          }
        ),
        (
          "notes",
          {
            if let folder = screen.inspector.presentedFolder {
              screen.inspector.folderClosed(folder)
            }
            screen.notes.toggle()
          }
        ),
        ("typed", { screen.typeForProof(note) }),
        ("window", { screen.notes.detach() }),
        ("reattached", { screen.notes.attach() }),
      ]
      var step = 0
      NativeHooks.every(milliseconds: 4_000) {
        guard step < steps.count else {
          // Typed, then quit at once: the quit writes it.
          screen.typeForProof(note + "\nlast words")
          quit()
          return false
        }
        let current = steps[step]
        step += 1
        current.act()
        // Read once the popovers have opened or closed.
        NativeHooks.afterDelay(seconds: 1.5) {
          let shown = screen.shown
          write(
            [
              "step": current.name, "usage": shown.usage, "folder": shown.folder,
              "notes": shown.notes, "text": shown.notesText ?? "",
              "detached": screen.notes.opening?.isDetached ?? false,
              "bar": screen.inspector.statusBar != nil,
              "lines": screen.inspector.usageLines.count,
              "links": screen.linksForProof,
            ], to: path)
        }
        return true
      }
    }

    private static func write(_ content: [String: Any], to path: String) {
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
  }
#endif
