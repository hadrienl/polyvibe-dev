#if os(Linux)
  import CGtk
  import CSidebarGtk
  import Foundation
  import Gtk
  import VibeDesktopComposition

  /// A question in `CSidebarGtk`'s modal message dialog.
  @MainActor
  final class GtkQuestionDialog {
    private final class Answered {
      let answer: @MainActor (Int, Bool) -> Void
      /// The dialog no longer exists, answered or destroyed with its window.
      let gone: @MainActor () -> Void
      init(
        _ answer: @escaping @MainActor (Int, Bool) -> Void, gone: @escaping @MainActor () -> Void
      ) {
        self.answer = answer
        self.gone = gone
      }
    }

    private let question: WindowQuestion
    private let answered: @MainActor (Int, Bool) -> Void
    private var dialog: UnsafeMutableRawPointer?

    init(_ question: WindowQuestion, answered: @escaping @MainActor (Int, Bool) -> Void) {
      self.question = question
      self.answered = answered
    }

    var isOpen: Bool { dialog != nil }

    func open(over window: NativeWindow) {
      let box = Answered(
        { [weak self, answered] answer, dontAskAgain in
          self?.dialog = nil
          answered(answer, dontAskAgain)
        }, gone: { [weak self] in self?.dialog = nil })
      gtk_window_present(
        UnsafeMutableRawPointer(window.widgetPointer).assumingMemoryBound(to: GtkWindow.self))
      let titles = question.answers.map { strdup($0) }
      defer { titles.forEach { free($0) } }
      let pointers = titles.map { $0.map { UnsafePointer($0) } }
      let check = question.dontAskAgain.map { strdup($0) } ?? nil
      defer { free(check) }
      dialog = pointers.withUnsafeBufferPointer { answers in
        polyvibe_question_show(
          UnsafeMutableRawPointer(window.widgetPointer), question.title, question.message,
          answers.baseAddress, answers.count, Int32(question.defaultAnswer),
          Int32(question.cancelAnswer), check,
          { context, answer, checked in
            guard let context else { return }
            let answered = Unmanaged<Answered>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { answered.answer(Int(answer), checked != 0) }
          }, Unmanaged.passRetained(box).toOpaque(),
          { context in
            guard let context else { return }
            let answered = Unmanaged<Answered>.fromOpaque(context).takeRetainedValue()
            MainActor.assumeIsolated { answered.gone() }
          })
      }
    }

    /// For the interface proof: the answers on screen, and those that do not fit in their button. A
    /// button of GTK's dialog is as wide as its text: one drawn with an ellipsis, or a dialog wider
    /// than `room`, is an answer that cannot be read.
    func answersForProof(room: Int) -> (shown: [String], cut: [String]) {
      guard let dialog else { return ([], []) }
      let widget = dialog.assumingMemoryBound(to: GtkWidget.self)
      guard gtk_widget_get_mapped(widget) != 0 else { return ([], []) }
      guard Int(gtk_widget_get_width(widget)) <= room else {
        return (question.answers, question.answers)
      }
      return (question.answers, NativeAccessibility.cutTitles(in: widget))
    }

    /// The window manager's close, which answers as Escape does.
    func cancel() {
      if let dialog { gtk_window_close(OpaquePointer(dialog).map { UnsafeMutablePointer($0) }) }
    }

    /// Taken away without an answer: the model no longer asks.
    func close() {
      guard let dialog else { return }
      self.dialog = nil
      polyvibe_question_close(dialog)
    }
  }
#endif
