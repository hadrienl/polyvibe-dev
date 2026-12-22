#if os(Windows)
  import Foundation
  import VibeDesktopComposition
  import WinSDK
  import WinUI
  import WinUIBackend
  import WindowsFoundation

  /// A question in a WinUI `ContentDialog`: its buttons are the answers, its close button the one
  /// that cancels, which Escape presses too.
  @MainActor
  final class WinUIQuestionDialog {
    private let question: WindowQuestion
    private let answered: @MainActor (Int, Bool) -> Void
    private let dialog = WinUI.ContentDialog()
    private let check = WinUI.CheckBox()
    /// The answers of the primary and the secondary button.
    private let buttons: [Int]
    private(set) var isOpen = false
    private var isClosed = false

    init(_ question: WindowQuestion, answered: @escaping @MainActor (Int, Bool) -> Void) {
      self.question = question
      self.answered = answered
      buttons = question.answers.indices.filter { $0 != question.cancelAnswer }
      let title = WinUI.TextBlock()
      title.text = question.title
      title.textWrapping = .wrap
      dialog.title = title
      let content = WinUI.StackPanel()
      content.orientation = .vertical
      content.spacing = 12
      if !question.message.isEmpty {
        let message = WinUI.TextBlock()
        message.text = question.message
        message.textWrapping = .wrap
        content.children.append(message)
      }
      if let dontAskAgain = question.dontAskAgain {
        check.content = dontAskAgain
        content.children.append(check)
      }
      // The report of a batch can be longer than the window.
      let scroll = WinUI.ScrollViewer()
      scroll.horizontalScrollBarVisibility = .disabled
      scroll.verticalScrollBarVisibility = .auto
      scroll.content = content
      dialog.content = scroll
      if let first = buttons.first { dialog.primaryButtonText = question.answers[first] }
      if buttons.count > 1 { dialog.secondaryButtonText = question.answers[buttons[1]] }
      dialog.closeButtonText = question.answers[question.cancelAnswer]
      dialog.defaultButton =
        if question.defaultAnswer == buttons.first {
          .primary
        } else if buttons.count > 1, question.defaultAnswer == buttons[1] {
          .secondary
        } else {
          .close
        }
    }

    func open(over window: NativeWindow) {
      guard !isClosed else { return }
      // No root before the window has shown its content; and one dialog at a time, whoever's: the
      // one before this may still be closing. Tried again until it opens.
      guard let root = window.content?.xamlRoot else {
        retry(over: window)
        return
      }
      // Closed from the taskbar while minimized: the question would wait unseen.
      let handle = HWND(bitPattern: Int(window.appWindow.id.value))
      if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
      dialog.xamlRoot = root
      do {
        guard let shown = try dialog.showAsync() else { return }
        isOpen = true
        shown.completed = { [weak self] operation, _ in
          let result = (try? operation?.getResults()) ?? ContentDialogResult.none
          MainActor.assumeIsolated { self?.finished(result) }
        }
      } catch {
        retry(over: window)
      }
    }

    private func retry(over window: NativeWindow) {
      NativeHooks.afterDelay(seconds: 0.2) { [weak self, weak window] in
        if let window { self?.open(over: window) }
      }
    }

    private func finished(_ result: ContentDialogResult) {
      isOpen = false
      guard !isClosed else { return }
      isClosed = true
      let answer =
        switch result {
        case .primary: buttons.first ?? question.cancelAnswer
        case .secondary: buttons.count > 1 ? buttons[1] : question.cancelAnswer
        default: question.cancelAnswer
        }
      answered(answer, question.dontAskAgain != nil && check.isChecked == true)
    }

    /// Closed by itself, which answers as Escape does.
    func cancel() {
      if isOpen { try? dialog.hide() }
    }

    /// Taken away without an answer: the model no longer asks.
    func close() {
      guard !isClosed else { return }
      isClosed = true
      if isOpen { try? dialog.hide() }
    }
  }
#endif
