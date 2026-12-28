import Foundation
import VibeApplication
import VibeDomain

/// The floating panel of Windows and Linux (#497), as its native window draws it: the Mac's bubble
/// (#41), beside its avatar (`FloatingPanelAvatar`). Lines and buttons, so that each system builds
/// them with its own widgets, in a window that never takes the keyboard by itself.
public struct FloatingPanelForm: Equatable {
  public enum Style: Equatable {
    case title, heading, body, code, caption
  }

  public enum Action: Equatable {
    case answer(AgentAnswer)
    case choose(option: Int, question: Int)
    case sendAnswers
    case openLink(URL)
    case openSession
    case previous, next
    case fold, unfold
  }

  public struct Line: Equatable {
    public let text: String
    public let style: Style
  }

  public struct Button: Equatable {
    /// How much it stands out.
    public enum Role: Equatable {
      /// The first answer, what is there to be pressed.
      case main
      case plain
      /// Beside the answers.
      case quiet
    }

    /// An option of a question: chosen or not, one of them or several.
    public struct Mark: Equatable {
      public let isChosen: Bool
      public let allowsMultipleChoices: Bool

      public init(isChosen: Bool, allowsMultipleChoices: Bool) {
        self.isChosen = isChosen
        self.allowsMultipleChoices = allowsMultipleChoices
      }
    }

    public let title: String
    public let help: String?
    public let action: Action
    public var isEnabled = true
    public var role = Role.plain
    public var mark: Mark?
  }

  /// A line or a button, in the order they are read.
  public enum Element: Equatable {
    case line(Line)
    case button(Button)
  }

  /// A line, or the buttons that share one.
  public enum Row: Equatable {
    case line(Line)
    case buttons([Button])
  }

  /// The request the buttons answer; `nil` when none waits.
  public let request: AgentRequestID?
  /// The previous one, the next, and the fold: icons, by their action. Folded, the one that says
  /// how many wait.
  public let header: [Button]
  public let position: String?
  public let elements: [Element]

  /// Whose request it is, which shares the header's line.
  public var headline: String? {
    guard case .line(let line) = elements.first, line.style == .title else { return nil }
    return line.text
  }

  /// What is under the header. The answers share a line while their titles are short.
  public var rows: [Row] {
    var rows: [Row] = []
    var answers: [Button] = []
    func flush() {
      let letters = answers.reduce(0) { $0 + $1.title.count }
      if answers.count <= 3, letters <= 30 {
        if !answers.isEmpty { rows.append(.buttons(answers)) }
      } else {
        rows += answers.map { .buttons([$0]) }
      }
      answers = []
    }
    for element in headline == nil ? elements[...] : elements.dropFirst() {
      if case .button(let button) = element, case .answer = button.action {
        answers.append(button)
        continue
      }
      flush()
      switch element {
      case .line(let line): rows.append(.line(line))
      case .button(let button): rows.append(.buttons([button]))
      }
    }
    flush()
    return rows
  }

  @MainActor
  public init(_ requests: RequestPalettePresentation, panel: FloatingRequestPanelModel) {
    let count = panel.requests.count
    guard let pending = panel.current else {
      request = nil
      header = []
      position = nil
      // The avatar kept on screen says nothing: it is there to be seen.
      // Folded, nothing but the avatar shows, an outcome no more than a request.
      let text =
        panel.isCollapsed
        ? nil
        : requests.outcome?.text ?? (panel.idle == .avatarOnly ? nil : RequestWording.noRequest)
      elements = text.map { [.line(Line(text: $0, style: .caption))] } ?? []
      return
    }
    let card = requests.card(for: pending)
    request = card.id
    if panel.isCollapsed {
      header = [Button(title: RequestWording.waiting(count), help: nil, action: .unfold)]
      position = nil
      elements = []
      return
    }
    let place = panel.position
    position = count > 1 ? place.map { "\($0.index) / \($0.count)" } : nil
    var header: [Button] = []
    if count > 1, let place {
      header += [
        Button(
          title: RequestWording.previous, help: RequestWording.previous, action: .previous,
          isEnabled: place.index > 1),
        Button(
          title: RequestWording.next, help: RequestWording.next, action: .next,
          isEnabled: place.index < count),
      ]
    }
    self.header =
      header + [Button(title: RequestWording.fold, help: RequestWording.fold, action: .fold)]
    elements = Self.elements(of: card, outcome: requests.outcome?.text)
  }

  private static func elements(of card: RequestCardForm, outcome: String?) -> [Element] {
    func line(_ text: String?, _ style: Style) -> [Element] {
      guard let text, !text.isEmpty else { return [] }
      return [.line(Line(text: text, style: style))]
    }
    var elements = line(card.sessionName, .title) + line(card.identity, .caption)
    elements += line(card.subagent, .caption) + line(card.title, .heading)
    // Whole, above the answers: nobody allows a command whose end is hidden. The panel scrolls.
    elements += line(card.subject, card.isSubjectCode ? .code : .body)
    elements += card.notes.flatMap { line($0, .caption) }
    for question in card.questions {
      elements += line(question.header, .caption) + line(question.text, .body)
      elements += question.options.map { option in
        .button(
          Button(
            title: option.label, help: option.detail,
            action: .choose(option: option.id, question: question.id),
            isEnabled: question.canChoose && !card.isSending, role: .quiet,
            mark: Button.Mark(
              isChosen: option.isChosen, allowsMultipleChoices: question.allowsMultipleChoices)))
      }
    }
    if let title = card.sendTitle {
      elements.append(
        .button(
          Button(
            title: title, help: nil, action: .sendAnswers, isEnabled: card.canSend, role: .main)))
    }
    if let link = card.link {
      elements += line(link.host, .caption)
      elements.append(
        .button(Button(title: link.title, help: nil, action: .openLink(link.url))))
    }
    elements += line(card.reason, .caption)
    elements += card.answers.enumerated().map { index, answer in
      .button(
        Button(
          title: answer.title, help: answer.help, action: .answer(answer.answer),
          isEnabled: !card.isSending, role: index == 0 ? .main : .plain))
    }
    elements.append(
      .button(Button(title: card.openTitle, help: nil, action: .openSession, role: .quiet)))
    return elements + line(outcome, .caption)
  }

}

extension RequestPalettePresentation {
  /// A button of the floating panel, for the request it was drawn for: the one on screen by the
  /// time the click arrives may be another.
  public func perform(_ action: FloatingPanelForm.Action, on request: AgentRequestID?) {
    guard let panel = model.floatingPanel else { return }
    switch action {
    case .previous: panel.show(offset: -1)
    case .next: panel.show(offset: 1)
    case .fold, .unfold: panel.toggleCollapsed()
    case .answer(let answer):
      if let request { send(answer, to: request) }
    case .choose(let option, let question):
      if let request { choose(option: option, ofQuestion: question, in: request) }
    case .sendAnswers:
      if let request { sendChoices(in: request) }
    case .openLink(let url):
      if let request { model.openRequestLink(url, for: request) }
    case .openSession:
      if let request { model.openSession(for: request) }
    }
  }
}
