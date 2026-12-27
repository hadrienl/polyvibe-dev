#if os(Linux) || os(Windows)
  import VibeApplication
  import VibeDesktopComposition

  #if os(Windows)
    typealias NativeQuestionDialog = WinUIQuestionDialog
  #else
    typealias NativeQuestionDialog = GtkQuestionDialog
  #endif

  /// The window's questions (#493, #494), each in a native dialog over it, one at a time: WinUI
  /// shows no two, and SwiftCrossUI's alerts have neither a message nor "Don't ask again".
  @MainActor
  final class QuestionDialogs {
    private let questions: WindowQuestions
    private unowned let window: NativeWindow
    private var watch: InspectorWatch<WindowQuestion?>?
    private var shown: (question: WindowQuestion, dialog: NativeQuestionDialog)?

    private let diagnostics: Diagnostics

    init(questions: WindowQuestions, window: NativeWindow, diagnostics: Diagnostics) {
      self.diagnostics = diagnostics
      self.questions = questions
      self.window = window
      watch = InspectorWatch({ questions.current }) { [weak self] in self?.show($0) }
    }

    /// Whether one is on screen, for the interface proof.
    var isOpen: Bool { shown?.dialog.isOpen ?? false }
    func cancelForProof() { shown?.dialog.cancel() }
    var answersForProof: (shown: [String], cut: [String]) {
      #if os(Windows)
        shown?.dialog.answersForProof ?? ([], [])
      #else
        // The width of a small screen.
        shown?.dialog.answersForProof(room: 1_280) ?? ([], [])
      #endif
    }

    private func show(_ question: WindowQuestion?) {
      // The same question, its words read again: the dialog the user is reading stays.
      guard question?.id != shown?.question.id else { return }
      shown?.dialog.close()
      shown = nil
      guard let question else { return }
      let dialog = NativeQuestionDialog(question) { [weak self] answer, dontAskAgain in
        guard let self, self.shown?.question.id == question.id else { return }
        self.shown = nil
        self.diagnostics.record(
          .interface, .debug, "ui.questionAnswered", ["answer": .count(answer)])
        self.questions.answer(answer, to: question, dontAskAgain: dontAskAgain)
      }
      shown = (question, dialog)
      diagnostics.step("ui.questionShown") { dialog.open(over: window) }
    }
  }
#endif
