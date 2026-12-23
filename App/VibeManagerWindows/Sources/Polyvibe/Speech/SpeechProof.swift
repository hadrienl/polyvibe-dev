#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDomain
  import VibePresentation

  /// Opt-in run of dictation and of the voice in the real window (#511), when
  /// `POLYVIBE_SPEECH_REPORT` names a file: a session of the mock agent, the model offered and
  /// downloaded, a recording dictated in the microphone's place (`POLYVIBE_SPEECH_RECORDING`) and
  /// inserted at the caret, an answer read and stopped. What the window shows is written at each
  /// step, which a script waits for and screenshots.
  @MainActor
  enum SpeechProof {
    static func run(on model: AppModel) {
      let variables = ProcessInfo.processInfo.environment
      guard let path = variables["POLYVIBE_SPEECH_REPORT"], !path.isEmpty else { return }
      Task {
        do {
          try await steps(model, folder: variables["POLYVIBE_SPEECH_FOLDER"] ?? "", report: path)
        } catch {
          write("failed: \(error)", to: path)
        }
      }
    }

    private struct Stuck: Error {
      let step: String
    }

    private static func steps(_ model: AppModel, folder: String, report: String) async throws {
      let speech = SpeechScreen.shared.presentation
      let field = SpeechScreen.shared.field
      func reach(_ step: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<6_000 {
          if condition() {
            // Drawn before it is said, and left on screen for the screenshot.
            try await Task.sleep(for: .milliseconds(700))
            write(step, to: report)
            try await Task.sleep(for: .seconds(2))
            return
          }
          try await Task.sleep(for: .milliseconds(100))
        }
        throw Stuck(step: step)
      }
      func shows(_ notice: String) -> Bool {
        SpeechScreen.shared.panel.value?.notices.contains { $0.id == notice } == true
      }

      model.dictation?.settings.variant = .small
      model.beginNewSession()
      guard let sheet = model.newSessionModel else { throw Stuck(step: "sheet") }
      await sheet.load()
      await sheet.refreshAgents(forceRefresh: false)
      await sheet.select(agent: "mock")
      sheet.draft.name = "Dictation"
      sheet.draft.initialPrompt = "Say hello"
      await sheet.folderChosen(folder)
      guard let made = await sheet.submit() else { throw Stuck(step: "session") }
      await model.complete(made)
      model.select(made.session.id)
      try await reach("composer") {
        SpeechScreen.shared.panel.value?.microphone?.isEnabled == true
          && speech.conversation?.lastAgentAnswerID != nil
      }
      guard let conversation = speech.conversation else { throw Stuck(step: "conversation") }

      speech.toggleDictation()
      if ProcessInfo.processInfo.environment["POLYVIBE_SPEECH_RECORDING"] == "denied" {
        return try await reach("denied") { shows("denied") }
      }
      try await reach("offer") { shows("offer") }
      speech.perform(.acceptDownload)
      try await reach("ready") { shows("ready") }

      conversation.draft = "Voici : fin"
      try await Task.sleep(for: .milliseconds(500))
      field.placeCaret(at: 7)
      try await Task.sleep(for: .milliseconds(300))
      speech.perform(.dictate)
      try await reach("recording") { shows("recording") }
      try await Task.sleep(for: .seconds(9))
      speech.toggleDictation()
      try await reach("inserted") {
        let text = field.shownText.lowercased()
        return !shows("transcribing") && text.hasPrefix("voici : ") && text.hasSuffix(" fin")
          && text.contains("renard") && conversation.draft.lowercased().contains("renard")
      }

      if let readAloud = model.readAloud, let answer = conversation.lastAgentAnswerID {
        if readAloud.program != nil {
          // Piper (#511): asked to read without it, the settings show what it is before anything
          // is downloaded; then it is, for real, by the page's own button.
          readAloud.settings.language = .english
          Shell.shared.conversation.reader.perform(.readAloud(answer))
          func row() -> SettingsRow? {
            SettingsForm.sections(of: .dictation, model: model).flatMap(\.rows)
              .first { $0.id == "reading-program" }
          }
          try await reach("voice-offer") {
            model.settingsPage == .dictation && row()?.buttons.first?.id == "download"
          }
          row()?.buttons.first?.perform()
          try await reach("voice-ready") { row()?.buttons.first?.id == "delete" }
        }
        Shell.shared.conversation.reader.perform(.readAloud(answer))
        try await reach("reading") { shows("reading") }
        Shell.shared.conversation.reader.perform(.readAloud(answer))
        try await reach("silent") { !shows("reading") && !shows("reading-failed") }
        #if os(Windows)
          // Started again while the reading stopped is still being made, over and over, as on ▶
          // pressed again and again: Windows' engine ended the application (#834).
          for _ in 0..<40 {
            Shell.shared.conversation.reader.perform(.readAloud(answer))
            try await Task.sleep(for: .milliseconds(40))
            Shell.shared.conversation.reader.perform(.readAloud(answer))
          }
          Shell.shared.conversation.reader.perform(.readAloud(answer))
          try await reach("read-again") { shows("reading") }
          Shell.shared.conversation.reader.perform(.readAloud(answer))
          try await reach("silent-again") { !shows("reading") && !shows("reading-failed") }
        #endif
      }
      write("done", to: report)
    }

    private static func write(_ step: String, to path: String) {
      let content: [String: Any] = [
        "step": step, "field": SpeechScreen.shared.field.shownText,
        "notices": SpeechScreen.shared.panel.value?.notices.map(\.title) ?? [],
      ]
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
  }
#endif
