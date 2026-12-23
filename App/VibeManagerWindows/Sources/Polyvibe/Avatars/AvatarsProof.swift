#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  /// Opt-in report of the page of the avatars for the interface proof (#510), when
  /// `POLYVIBE_AVATARS_REPORT` names a file: what the page shows, four times a second. What the
  /// system's file dialogs answer, and the buttons, are asked by a line in `<report>.command`:
  ///   open avatars     shows the page, as “Manage Avatars…” does
  ///   import <path>    the archive the file dialog answers
  ///   keep selected    keeps the draft selected, and puts it in the floating panel
  ///   export <path>    where the save dialog says to write the avatar in use
  @MainActor
  enum AvatarsProof {
    private static var expressions: Set<AvatarExpression> = []
    /// What the system really drew, for each size: the page's pictures are counted from it, not
    /// from the library.
    private static var drawn: [Int: Set<ObjectIdentifier>] = [:]
    private static let isRequested =
      ProcessInfo.processInfo.environment["POLYVIBE_AVATARS_REPORT"] != nil

    static func drew(_ image: DesktopAvatarImage, points: Int) {
      if isRequested { drawn[points, default: []].insert(ObjectIdentifier(image)) }
    }

    private static func isDrawn(_ image: DesktopAvatarImage?, points: Int) -> Bool {
      image.map { drawn[points]?.contains(ObjectIdentifier($0)) ?? false } ?? false
    }

    static func run(on screen: AvatarsScreen, model: AppModel) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_AVATARS_REPORT"] else {
        return
      }
      let command = URL(fileURLWithPath: path + ".command")
      NativeHooks.every(milliseconds: 100) {
        if let line = try? String(contentsOf: command, encoding: .utf8) {
          try? FileManager.default.removeItem(at: command)
          let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1).map(String.init)
          if words.count == 2 { perform(words[0], words[1], on: screen, model: model) }
        }
        let form = screen.form.value
        let face = screen.face.value
        if isDrawn(face.image, points: AvatarsPage.facePoints) {
          expressions.insert(face.expression)
        }
        let content: [String: Any] = [
          "page": String(describing: model.settingsPage),
          "rows": form.rows.map(\.name),
          "pictures": form.rows.filter { isDrawn($0.image, points: AvatarsPage.rowPoints) }.count,
          "inUse": screen.page.library.inUse.description,
          "selected": form.preview?.name ?? "",
          "isDraft": form.preview?.usesKeptDraft != nil,
          "notes": form.preview?.notes.map(\.text) ?? [],
          "tiles": form.preview?.tiles.filter {
            isDrawn($0.image, points: AvatarsPage.tilePoints)
          }.count ?? 0,
          "expressions": expressions.map(\.rawValue).sorted(),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys]) {
          try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return true
      }
    }

    private static func perform(
      _ command: String, _ argument: String, on screen: AvatarsScreen, model: AppModel
    ) {
      let page = screen.page
      switch command {
      case "open": model.settingsPage = .avatars
      case "import": Task { await page.importArchive(at: URL(fileURLWithPath: argument)) }
      case "keep":
        guard let draft = page.library.selectedEntry, draft.isDraft else { return }
        page.setUsesKeptDraft(true)
        page.perform(.keep(draft.id))
      case "export":
        let id = page.library.inUse
        Task {
          await page.export(id, includingDescription: true, to: URL(fileURLWithPath: argument))
        }
      default: break
      }
    }
  }
#endif
