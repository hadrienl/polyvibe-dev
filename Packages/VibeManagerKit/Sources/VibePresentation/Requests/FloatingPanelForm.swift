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
    public let title: String
    public let help: String?
    public let action: Action
    public var isEnabled = true
  }

  /// A line or a button, in the order they are read.
  public enum Element: Equatable {
    case line(Line)
    case button(Button)
  }

  /// The request the buttons answer; `nil` when none waits.
  public let request: AgentRequestID?
  /// "2 / 3", the previous one and the next, and the fold.
  public let header: [Button]
  public let position: String?
  public let elements: [Element]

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
          title: "‹", help: RequestWording.previous, action: .previous,
          isEnabled: place.index > 1),
        Button(
          title: "›", help: RequestWording.next, action: .next, isEnabled: place.index < count),
      ]
    }
    self.header = header + [Button(title: "–", help: RequestWording.fold, action: .fold)]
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
        let mark =
          question.allowsMultipleChoices
          ? (option.isChosen ? "☑ " : "☐ ") : (option.isChosen ? "● " : "○ ")
        return .button(
          Button(
            title: mark + option.label, help: option.detail,
            action: .choose(option: option.id, question: question.id),
            isEnabled: question.canChoose && !card.isSending))
      }
    }
    if let title = card.sendTitle {
      elements.append(
        .button(Button(title: title, help: nil, action: .sendAnswers, isEnabled: card.canSend)))
    }
    if let link = card.link {
      elements += line(link.host, .caption)
      elements.append(
        .button(Button(title: link.title, help: nil, action: .openLink(link.url))))
    }
    elements += line(card.reason, .caption)
    elements += card.answers.map {
      .button(
        Button(
          title: $0.title, help: $0.help, action: .answer($0.answer), isEnabled: !card.isSending))
    }
    elements.append(
      .button(Button(title: card.openTitle, help: nil, action: .openSession)))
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
