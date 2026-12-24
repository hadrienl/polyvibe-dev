#if os(Linux) || os(Windows)
  import Foundation
  import VibeDesktopComposition

  /// Opt-in run of a question with long answers in every language (#849) for the interface proof,
  /// when `POLYVIBE_QUESTIONS_REPORT` names a file and `POLYVIBE_QUESTIONS` the questions to ask, a
  /// list of `Sample`. Each is held a while for a screenshot, its buttons measured, then left as
  /// Escape leaves it; the application quits after the last.
  @MainActor
  enum QuestionsProof {
    private struct Sample: Decodable {
      let language: String
      let title: String
      let message: String
      let answers: [String]
      /// Asked in the system's own dialog, which cuts them on Windows: the measure must see it.
      let isUnwrapped: Bool?
    }

    private struct Reading: Encodable {
      let language: String
      let shown: [String]
      let cut: [String]
    }

    private struct Report: Encodable {
      var readings: [Reading] = []
    }

    static func run(on shell: Shell) {
      let variables = ProcessInfo.processInfo.environment
      guard let path = variables["POLYVIBE_QUESTIONS_REPORT"],
        let questions = variables["POLYVIBE_QUESTIONS"],
        let data = FileManager.default.contents(atPath: questions),
        let samples = try? JSONDecoder().decode([Sample].self, from: data)
      else { return }
      Task {
        var report = Report()
        for (step, sample) in samples.enumerated() {
          #if os(Windows)
            WinUIQuestionDialog.wrapsAnswers = sample.isUnwrapped != true
          #endif
          let question = WindowQuestion(
            id: "proof-\(step)", title: sample.title, message: sample.message,
            answers: sample.answers, defaultAnswer: 0)
          let asked = Task { await shell.questions.ask(question).answer }
          // The first waits for the window; each, for the one before it to have closed.
          for _ in 0..<100 where shell.dialogs?.answersForProof.shown.isEmpty != false {
            try? await Task.sleep(for: .milliseconds(200))
          }
          try? await Task.sleep(for: .milliseconds(600))
          let answers: (shown: [String], cut: [String]) =
            shell.dialogs?.answersForProof ?? ([], [])
          report.readings.append(
            Reading(language: sample.language, shown: answers.shown, cut: answers.cut))
          await write(report, to: path)
          try? await Task.sleep(for: .milliseconds(1_500))
          shell.dialogs?.cancelForProof()
          _ = await asked.value
        }
        shell.quit()
      }
    }

    private static func write(_ report: Report, to path: String) async {
      guard let data = try? JSONEncoder().encode(report) else { return }
      // Windows refuses to replace a file while the script reads it.
      for _ in 0..<20 {
        if (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil { return }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }
#endif
