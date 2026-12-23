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

      if model.readAloud != nil, let answer = conversation.lastAgentAnswerID {
        Shell.shared.conversation.reader.perform(.readAloud(answer))
        try await reach("reading") { shows("reading") }
        Shell.shared.conversation.reader.perform(.readAloud(answer))
        try await reach("silent") { !shows("reading") && !shows("reading-failed") }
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
