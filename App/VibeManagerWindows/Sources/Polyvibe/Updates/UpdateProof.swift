#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain

  /// Opt-in report of the updates for the interface proof (#515), when `POLYVIBE_UPDATE_REPORT` names
  /// a file: which copy runs, what it asks and which agents run, written four times a second. The
  /// next version, opened by the update with the same environment, goes on in the same file. The
  /// script asks by a line in the file `<report>.command`:
  ///   check         looks for an update, as the Help menu does
  ///   answer <n>    answers the question on screen
  ///   agent <path>  creates a session of the mock agent in that folder, and launches it
  @MainActor
  enum UpdateProof {
    static func run(on shell: Shell) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_UPDATE_REPORT"] else {
        return
      }
      let command = URL(fileURLWithPath: path + ".command")
      let model = shell.environment.appModel
      let launcher = shell.environment.launcher
      NativeHooks.every(milliseconds: 250) {
        if let line = try? String(contentsOf: command, encoding: .utf8) {
          try? FileManager.default.removeItem(at: command)
          perform(line.trimmingCharacters(in: .whitespacesAndNewlines), on: shell)
        }
        let question = shell.questions.current
        let content: [String: Any] = [
          "pid": Int(ProcessInfo.processInfo.processIdentifier),
          "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
          "updates": model.updates.map { String(describing: $0.availability) } ?? "",
          "reach": model.updates.map { String(describing: $0.reach) } ?? "",
          "ready": shell.updates?.ready?.version ?? "",
          "question": question?.id ?? "",
          "title": question?.title ?? "",
          "message": question?.message ?? "",
          "answers": question?.answers ?? [],
          "isOpen": shell.dialogs?.isOpen ?? false,
          "running": model.sessions.filter { launcher.isRunning($0.id) }.map(\.name),
          "hosted": launcher.hostedRunningCount,
          "missing": model.newSessionModel?.missingRequirement ?? "",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys]) {
          try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return true
      }
    }

    private static func perform(_ line: String, on shell: Shell) {
      let words = line.split(separator: " ", maxSplits: 1).map(String.init)
      let model = shell.environment.appModel
      switch words.first {
      case "check": model.updates?.checkNow()
      case "answer":
        if let question = shell.questions.current, let answer = words.last.flatMap(Int.init) {
          shell.questions.answer(answer, to: question)
        }
      case "agent":
        guard let folder = words.last else { return }
        model.beginNewSession(folder: folder)
        Task {
          await model.newSessionModel?.folderChosen(folder)
          model.newSessionModel?.draft.initialPrompt = "Kept"
          // Once the agents are found.
          for _ in 0..<150 where model.newSessionModel?.canSubmit == false {
            try? await Task.sleep(for: .milliseconds(200))
          }
          model.submitNewSession(launching: true)
        }
      default: break
      }
    }
  }
#endif
