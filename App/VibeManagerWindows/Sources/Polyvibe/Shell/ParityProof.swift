#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition
  import VibePresentation

  /// Opt-in run of what the sidebar and the shell added (#493, #494) for the interface proof, when
  /// `POLYVIBE_PARITY_REPORT` names a file: the composer of a stopped session, the question before
  /// quitting, a session's icon and its theme over its conversation, the automatic archive's page,
  /// a question of the settings left without an answer, then the File menu's Quit. Each is held a
  /// few seconds for a screenshot, and what was on screen written at each step.
  @MainActor
  enum ParityProof {
    static func run(on shell: Shell) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_PARITY_REPORT"] else {
        return
      }
      let model = shell.environment.appModel
      if model.selectedSessionID == nil { model.select(model.sessions.first?.id) }
      guard let session = model.selectedSessionID else { return }
      let line = SidebarLineID.session(session)
      var answer: Int?
      let steps: [(name: String, act: @MainActor () -> Void)] = [
        ("stopped", {}),
        (
          "question",
          {
            let question = WindowQuestion.quitting(
              hosted: 2, inProcess: 1, hasSideTerminals: true)
            Task { answer = await shell.questions.ask(question).answer }
          }
        ),
        // As Escape would: the dialog answers for the button that cancels.
        ("cancelled", { shell.dialogs?.cancelForProof() }),
        ("icon", { shell.sidebar.perform(.changeIcon, on: [line]) }),
        (
          "theme",
          {
            model.cancelAppearanceEditing()
            shell.sidebar.perform(.changeTheme, on: [line])
          }
        ),
        (
          "archive",
          {
            model.cancelThemeEditing()
            shell.sidebar.perform(.archiveRules, on: [])
          }
        ),
        (
          "confirm",
          {
            model.settingsPage = .privacy
            // Once the window has read its new page.
            NativeHooks.afterDelay(seconds: 0.5) {
              let buttons = shell.settings.value.sections.flatMap(\.rows).flatMap(\.buttons)
              if let clear = buttons.first(where: { $0.id == "clear-usage" }) {
                SettingsQuestion.press(clear)
              }
            }
          }
        ),
        // Left as Escape leaves it: the application must still be there.
        ("kept", { SettingsQuestion.cancelForProof() }),
      ]
      var step = 0
      NativeHooks.every(milliseconds: 4_000) {
        guard step < steps.count else {
          shell.quit()
          return false
        }
        let current = steps[step]
        step += 1
        current.act()
        NativeHooks.afterDelay(seconds: 1.5) {
          let composer = shell.selectedSession.value?.composer
          write(
            [
              "step": current.name, "placeholder": composer?.placeholder ?? "",
              "shown": ComposerInput.showsPlaceholderForProof,
              "editable": composer?.editable ?? true,
              "question": shell.dialogs?.isOpen ?? false, "answer": answer ?? -1,
              "settingsQuestion": SettingsQuestion.isOpen,
              "settingsAnswer": SettingsQuestion.answerForProof ?? -1,
              "stages": shell.stages.value.map(\.id), "page": "\(shell.settings.value.page)",
              "sections": shell.settings.value.sections.map(\.id),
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
