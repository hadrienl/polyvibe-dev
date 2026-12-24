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
      // Its buttons exist once its template is there, before it is drawn.
      dialog.loaded.addHandler { [weak self] _, _ in
        MainActor.assumeIsolated { self?.wrapAnswers() }
      }
    }

    /// The dialog's three buttons share its width equally and hold one line, cut where it ends
    /// (#849): each answer is given a text that goes on under itself, and the buttons one height.
    private func wrapAnswers() {
      guard Self.wrapsAnswers else { return }
      for (button, answer) in answerButtons where !(button.content is WinUI.TextBlock) {
        let text = WinUI.TextBlock()
        text.text = answer
        text.textWrapping = .wrap
        text.textAlignment = .center
        button.content = text
        button.verticalAlignment = .stretch
        AutomationProperties.setName(button, answer)
      }
    }

    /// The buttons on screen, by the names WinUI's template gives them, and their answers.
    private var answerButtons: [(button: WinUI.Button, answer: String)] {
      let answers = [
        "PrimaryButton": dialog.primaryButtonText, "SecondaryButton": dialog.secondaryButtonText,
        "CloseButton": dialog.closeButtonText,
      ]
      return Self.elements(WinUI.Button.self, under: dialog).compactMap { button in
        guard let answer = answers[button.name], !answer.isEmpty else { return nil }
        return (button, answer)
      }
    }

    private static func elements<Element>(
      _ type: Element.Type, under element: WinUI.DependencyObject
    ) -> [Element] {
      (0..<VisualTreeHelper.getChildrenCount(element)).flatMap { index -> [Element] in
        guard let child = VisualTreeHelper.getChild(element, index) else { return [] }
        if let found = child as? Element { return [found] }
        return elements(type, under: child)
      }
    }

    /// Off, the dialog is WinUI's own: the interface proof checks that it sees an answer cut.
    static var wrapsAnswers = true

    /// For the interface proof: the answers on screen, and those that do not fit in their button.
    var answersForProof: (shown: [String], cut: [String]) {
      let buttons = answerButtons
      return (
        buttons.map(\.answer),
        buttons.filter { !Self.isWhole($0.answer, in: $0.button) }.map(\.answer)
      )
    }

    private static func isWhole(_ answer: String, in button: WinUI.Button) -> Bool {
      guard let shown = elements(WinUI.TextBlock.self, under: button).first, shown.text == answer
      else { return false }
      let (padding, border) = (button.padding, button.borderThickness)
      let width = button.actualWidth - padding.left - padding.right - border.left - border.right
      let height = button.actualHeight - padding.top - padding.bottom - border.top - border.bottom
      // The room the same text asks for: on one line, or in the width of the button.
      let text = WinUI.TextBlock()
      text.text = answer
      text.fontSize = shown.fontSize
      text.fontFamily = shown.fontFamily
      text.fontWeight = shown.fontWeight
      text.textWrapping = shown.textWrapping
      let room = shown.textWrapping == .noWrap ? Float.infinity : Float(width)
      guard (try? text.measure(Size(width: room, height: .infinity))) != nil else { return false }
      let asked = text.desiredSize
      return Double(asked.width) <= width + 0.5 && Double(asked.height) <= height + 0.5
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
