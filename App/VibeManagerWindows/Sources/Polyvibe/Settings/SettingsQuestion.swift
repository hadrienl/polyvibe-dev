#if os(Linux) || os(Windows)
  import VibeDesktopComposition
  import VibePresentation

  #if os(Linux)
    import CGtk
    import Gtk
  #endif

  /// What a button of the settings asks before it acts, in the native dialog of the window's
  /// questions (#499, #494), over the settings window.
  ///
  /// Not SwiftCrossUI's alert: on Windows, one with two buttons left by Escape answers for a third
  /// that does not exist, which ends the application; on Linux, Escape closes it unanswered, and
  /// the button then asks nothing any more.
  @MainActor
  enum SettingsQuestion {
    private static weak var window: NativeWindow?
    private static var dialog: NativeQuestionDialog?
    /// The last answer given, for the interface proof.
    private(set) static var answerForProof: Int?

    /// The settings window, each time one is made.
    static func attach(_ window: NativeWindow) { self.window = window }

    /// Acts at once, or once the question is answered.
    static func press(_ button: SettingsButton) {
      guard let question = WindowQuestion.confirming(button) else {
        button.perform()
        return
      }
      guard let window else { return }
      dialog?.close()
      let dialog = NativeQuestionDialog(question) { answer, _ in
        self.dialog = nil
        answerForProof = answer
        if answer != question.cancelAnswer { button.perform() }
      }
      self.dialog = dialog
      dialog.open(over: window)
    }

    /// The settings window is closed: nothing is left to answer.
    static func closed() {
      dialog?.close()
      dialog = nil
    }

    static var isOpen: Bool { dialog?.isOpen ?? false }
    static func cancelForProof() { dialog?.cancel() }

    #if os(Linux)
      /// The buttons of the settings whose title is drawn cut; `nil` when no settings are shown.
      static var cutTitlesForProof: [String]? {
        guard let window, gtk_widget_get_mapped(window.widgetPointer) != 0 else { return nil }
        return NativeAccessibility.cutTitles(in: window.widgetPointer)
      }
    #endif
  }
#endif
