import Foundation
import Observation
import VibeApplication
import VibeDomain

/// A request as the palette of Windows and Linux draws it (#497): what the Mac's `RequestCard`
/// shows, read as one value. What it says came from the agent: made safe to show, never
/// interpreted.
public struct RequestCardForm: Equatable, Identifiable {
  /// A button that answers, and the answer it sends.
  public struct Answer: Equatable, Identifiable {
    public let title: String
    /// What it does besides, or what it allows from now on.
    public let help: String?
    public let answer: AgentAnswer
    public var id: String { title }
  }

  public struct Option: Equatable, Identifiable {
    public let id: Int
    public let label: String
    public let detail: String?
    public let isChosen: Bool
  }

  public struct Question: Equatable, Identifiable {
    public let id: Int
    public let header: String?
    public let text: String
    public let options: [Option]
    /// The preview of the option chosen, else of the first that has one.
    public let preview: String?
    public let allowsMultipleChoices: Bool
    public let canChoose: Bool
    public let offersText: Bool
    /// The free answer given, not sent yet.
    public let writtenAnswer: String?
    public let isWriting: Bool
  }

  public struct Link: Equatable {
    public let title: String
    public let url: URL
    public let host: String
  }

  public let id: AgentRequestID
  public let sessionName: String
  /// Agent · folder · branch: two sessions of the same name are told apart by where they work.
  public let identity: String
  public let received: String
  public let subagent: String?
  public let title: String
  /// The Mac's symbol of what is asked.
  public let symbolName: String
  /// What the tool works on, the plan's beginning, or the CLI's words.
  public let subject: String?
  /// A command, a path: in a fixed-width font.
  public let isSubjectCode: Bool
  public let notes: [String]
  public let details: String?
  public let detailsTitle: String
  public let questions: [Question]
  /// "Send Answers", while the questions are answered together.
  public let sendTitle: String?
  public let canSend: Bool
  public let link: Link?
  /// Why it is answered in its session only.
  public let reason: String?
  /// Nothing here can answer it, nor will in a moment: only the agent's terminal does.
  public let isTerminalOnly: Bool
  public let answers: [Answer]
  public let openTitle: String
  public let isSending: Bool
  /// Whether it can be talked over in its session's aside (#921).
  public let offersAside: Bool
  public let accessibilityLabel: String
}

/// The palette of the agents' requests on Windows and Linux (#497), at the foot of the sidebar: the
/// Mac's `RequestPalette`, over the same requests answered through `AppModel.answer(_:to:)`. It
/// holds what is chosen and not sent yet, which the views, made again at each change, cannot.
@MainActor
@Observable
public final class RequestPalettePresentation {
  @ObservationIgnored public let model: AppModel
  /// The choices made in each request, by question, until they are sent.
  private var choices: [AgentRequestID: [Int: AgentQuestionAnswer]] = [:]
  private var writing: Writing?
  /// Read again for the ages to follow.
  private var now = Date()

  private struct Writing: Equatable {
    let request: AgentRequestID
    let question: Int
  }

  public init(model: AppModel) {
    self.model = model
  }

  /// Asks about a request in its session's aside: it stays as it is (#677).
  public func talkOver(_ card: RequestCardForm) {
    guard let pending = model.conversationRequest, pending.id == card.id else { return }
    model.openAside(for: pending.session.id, quoting: nil, about: card.id)
  }

  // MARK: - What it shows

  public var cards: [RequestCardForm] { model.pendingRequests.map { card(for: $0) } }

  /// The request of the session on screen, which its conversation shows (#886): the palette leaves
  /// it out.
  public var conversationCard: RequestCardForm? { model.conversationRequest.map { card(for: $0) } }

  public var isCollapsed: Bool { model.isRequestPaletteCollapsed }

  /// What the last answer did, for a moment, and how long it stays.
  public var outcome: (id: UUID, text: String, seconds: Double)? {
    model.requestOutcome.map { outcome in
      let text = AppModel.announcement(
        of: outcome.answer, outcome: outcome.outcome, sessionName: outcome.sessionName)
      return (outcome.id, String(localized: text), outcome.outcome == .sent ? 2 : 5)
    }
  }

  public func card(for pending: PendingRequest) -> RequestCardForm {
    let request = pending.request
    let kinds = pending.answering.answers
    let isSending = model.answeringRequestIDs.contains(pending.id)
    var subject = RequestPresentation.subject(of: request.content)
    var isCode = false
    var notes: [String] = []
    var details: String?
    var link: RequestCardForm.Link?
    var questions: [RequestCardForm.Question] = []
    var sendTitle: String?
    var canSend = false
    switch request.content {
    case .permission(let permission):
      isCode = true
      notes = Self.notes(on: permission, folderPath: pending.folderPath)
      details = permission.details.map(DisplaySafeText.visible)
    case .questions(let asked):
      subject = nil
      questions = asked.enumerated().map { index, question in
        self.question(question, at: index, of: pending.id, kinds: kinds)
      }
      if !Self.answersAtOnce(asked), asked.allSatisfy({ Self.canChoose(in: $0, kinds: kinds) }) {
        sendTitle = RequestWording.sendAnswers
        canSend = (choices[pending.id]?.count ?? 0) >= asked.count && !isSending
      }
    case .plan(let excerpt, let isComplete):
      subject = DisplaySafeText.visible(excerpt)
      if !isComplete { notes.append(RequestWording.planGoesOn) }
    case .elicitation(let elicitation):
      if let server = elicitation.server {
        notes.append(
          String(localized: RequestPresentation.serverLine(DisplaySafeText.visible(server))))
      }
      link = elicitation.url.map {
        RequestCardForm.Link(
          title: RequestWording.openLink, url: $0, host: $0.host() ?? $0.absoluteString)
      }
    case .inTerminal, .unreadable:
      break
    }
    var reason: String?
    var isTerminalOnly = false
    if case .inTerminalOnly(let why) = pending.answering {
      isTerminalOnly = why != .notYetShown || request.kind == .question
      reason = String(
        localized: RequestPresentation.terminalReason(why, isQuestion: request.kind == .question))
    }
    return RequestCardForm(
      id: pending.id, sessionName: pending.session.name,
      identity: [pending.agentName, pending.folderName, pending.branch].compactMap { $0 }
        .joined(separator: " · "),
      received: Self.age(of: request.receivedAt, now: now),
      subagent: RequestPresentation.subagentLine(for: pending).map { String(localized: $0) },
      title: String(localized: RequestPresentation.title(of: request.content)),
      symbolName: RequestPresentation.symbolName(of: request.content),
      subject: subject, isSubjectCode: isCode, notes: notes, details: details,
      detailsTitle: RequestWording.showAll, questions: questions, sendTitle: sendTitle,
      canSend: canSend, link: link, reason: reason, isTerminalOnly: isTerminalOnly,
      answers: Self.answers(to: request.content, kinds: kinds),
      openTitle: RequestWording.openSession, isSending: isSending,
      offersAside: model.offersAside(pending.session),
      accessibilityLabel: RequestPresentation.accessibilityLabel(for: pending, now: now))
  }

  /// The lines under what a permission would allow; the last says that some of it is missing, and
  /// that it is therefore allowed in the session only (#886).
  static func notes(on permission: AgentToolPermission, folderPath: String?) -> [String] {
    var notes: [String] = []
    if let purpose = permission.purpose { notes.append(DisplaySafeText.visible(purpose)) }
    if let folder = permission.workingDirectory, folder != folderPath {
      notes.append(DisplaySafeText.visible(folder))
    }
    if !permission.isComplete {
      notes.append(
        String(localized: RequestPresentation.terminalReason(.truncated, isQuestion: false)))
    }
    return notes
  }

  private static func age(of date: Date, now: Date) -> String {
    let formatter = Date.RelativeFormatStyle(presentation: .named)
    // Dated a moment ahead of the last reading, it would be "in 3 seconds".
    return formatter.format(min(date, max(now, Date())))
  }

  private func question(
    _ question: AgentQuestion, at index: Int, of id: AgentRequestID, kinds: Set<AgentAnswerKind>
  ) -> RequestCardForm.Question {
    let choice = choices[id]?[index]
    let options = question.options.enumerated().map { position, option in
      RequestCardForm.Option(
        id: position, label: DisplaySafeText.visible(option.label),
        detail: option.description.map(DisplaySafeText.visible),
        isChosen: Self.isChosen(position, in: choice))
    }
    let shown = question.previewedOption(
      highlighted: nil, chosen: options.first { $0.isChosen }?.id)
    var written: String?
    if case .text(let text) = choice { written = DisplaySafeText.visible(text) }
    return RequestCardForm.Question(
      id: index, header: question.header.map(DisplaySafeText.visible),
      text: DisplaySafeText.visible(question.text), options: options,
      preview: shown.flatMap { question.options[$0].preview }.map(DisplaySafeText.visible),
      allowsMultipleChoices: question.allowsMultipleChoices,
      canChoose: Self.canChoose(in: question, kinds: kinds),
      offersText: !question.allowsMultipleChoices && question.allowsFreeText
        && kinds.contains(.writeText),
      writtenAnswer: written, isWriting: writing == Writing(request: id, question: index))
  }

  /// The buttons under a request, in the Mac's order.
  static func answers(
    to content: AgentRequestContent, kinds: Set<AgentAnswerKind>
  ) -> [RequestCardForm.Answer] {
    typealias Answer = RequestCardForm.Answer
    let stops = RequestWording.stopsTheTurn
    let refuse = Answer(title: RequestWording.refuse, help: stops, answer: .deny)
    var answers: [Answer] = []
    switch content {
    case .permission(let permission):
      if kinds.contains(.allowOnce) {
        answers.append(Answer(title: RequestWording.allow, help: nil, answer: .allowOnce))
      }
      if kinds.contains(.allowAlways), let allow = permission.alwaysAllow {
        let title = String(localized: RequestPresentation.alwaysAllowTitle(allow))
        if kinds.contains(.allowEverywhere), let everywhere = permission.alwaysAllowEverywhere {
          // For this session, or everywhere: Antigravity offers both (#541).
          answers.append(Answer(title: title, help: nil, answer: .allowAlways))
          answers.append(
            Answer(
              title: String(localized: RequestPresentation.alwaysAllowTitle(everywhere)),
              help: nil, answer: .allowEverywhere))
        } else {
          answers.append(Answer(title: RequestWording.always, help: title, answer: .allowAlways))
        }
      }
      if kinds.contains(.deny) { answers.append(refuse) }
    case .unreadable:
      if kinds.contains(.deny) { answers.append(refuse) }
    case .elicitation:
      if kinds.contains(.allowOnce) {
        answers.append(Answer(title: RequestWording.allow, help: nil, answer: .allowOnce))
      }
      // Escape cancels a server's confirmation, and the agent's turn goes on.
      if kinds.contains(.deny) {
        answers.append(Answer(title: RequestWording.refuse, help: nil, answer: .deny))
      }
    case .plan:
      if kinds.contains(.approvePlan) {
        answers += [
          Answer(
            title: RequestWording.approveAccepting, help: nil, answer: .approvePlan(.acceptEdits)),
          Answer(title: RequestWording.approveAuto, help: nil, answer: .approvePlan(.autoMode)),
          Answer(
            title: RequestWording.approveReviewing, help: nil, answer: .approvePlan(.reviewEdits)),
        ]
      }
      if kinds.contains(.rejectPlan) {
        answers.append(Answer(title: RequestWording.reject, help: stops, answer: .rejectPlan))
      }
    case .inTerminal:
      if kinds.contains(.skipUpdate) {
        answers += [
          Answer(
            title: RequestWording.skip, help: nil, answer: .skipUpdate(untilNextVersion: false)),
          Answer(
            title: RequestWording.skipVersion, help: nil,
            answer: .skipUpdate(untilNextVersion: true)),
        ]
      }
      if kinds.contains(.trustFolder) {
        answers.append(Answer(title: RequestWording.trustFolder, help: nil, answer: .trustFolder))
      }
      if kinds.contains(.allowImports) {
        answers.append(Answer(title: RequestWording.allowImports, help: nil, answer: .allowImports))
      }
      if kinds.contains(.disableImports) {
        answers.append(
          Answer(title: RequestWording.disableImports, help: nil, answer: .disableImports))
      }
    case .questions:
      break
    }
    return answers
  }

  // MARK: - Commands

  public func send(_ answer: AgentAnswer, to id: AgentRequestID) {
    Task {
      if await model.answer(answer, to: id) { choices[id] = nil }
    }
  }

  /// One question of one choice is answered at a click; otherwise the choices go together.
  public func choose(option: Int, ofQuestion index: Int, in id: AgentRequestID) {
    guard let questions = questions(of: id), questions.indices.contains(index) else { return }
    if questions[index].allowsMultipleChoices {
      var ticked: Set<Int> = []
      if case .options(let chosen) = choices[id]?[index] { ticked = chosen }
      if ticked.remove(option) == nil { ticked.insert(option) }
      choices[id, default: [:]][index] = ticked.isEmpty ? nil : .options(ticked)
    } else {
      choose(.option(option), for: index, of: questions, in: id)
    }
  }

  /// "Other Answer…": the field of a free answer.
  public func write(question index: Int, in id: AgentRequestID) {
    writing = Writing(request: id, question: index)
  }

  public func cancelWriting() {
    writing = nil
    _ = model.focusSession()
  }

  public func submit(text: String, question index: Int, in id: AgentRequestID) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, let questions = questions(of: id) else { return }
    writing = nil
    choose(.text(text), for: index, of: questions, in: id)
    // The keyboard goes back where it was: the session on screen.
    _ = model.focusSession()
  }

  /// "Send Answers": one for each question, in their order.
  public func sendChoices(in id: AgentRequestID) {
    guard let questions = questions(of: id), let chosen = choices[id] else { return }
    let answers = questions.indices.compactMap { chosen[$0] }
    guard answers.count == questions.count else { return }
    send(.answers(answers), to: id)
  }

  /// The agent's own terminal in place of the conversation, with the keyboard: its dialog is there.
  public func openTerminal(for id: AgentRequestID) {
    model.setPresentation(.terminal, of: id.sessionID)
  }

  public func setCollapsed(_ isCollapsed: Bool) {
    model.setRequestPaletteCollapsed(isCollapsed)
  }

  /// The ages follow the clock; what was chosen in a request that is gone goes with it.
  public func refresh(now: Date = Date()) {
    let waiting = Set((model.floatingPanel?.requests ?? model.pendingRequests).map(\.id))
      .union(model.pendingRequests.map(\.id))
      .union(model.conversationRequest.map { [$0.id] } ?? [])
    if choices.keys.contains(where: { !waiting.contains($0) }) {
      choices = choices.filter { waiting.contains($0.key) }
    }
    if let writing, !waiting.contains(writing.request) { self.writing = nil }
    if !waiting.isEmpty { self.now = now }
  }

  private func choose(
    _ answer: AgentQuestionAnswer, for index: Int, of questions: [AgentQuestion],
    in id: AgentRequestID
  ) {
    if Self.answersAtOnce(questions) {
      send(.answers([answer]), to: id)
    } else {
      choices[id, default: [:]][index] = answer
    }
  }

  private func questions(of id: AgentRequestID) -> [AgentQuestion]? {
    guard let request = model.allPendingRequests.first(where: { $0.id == id })?.request,
      case .questions(let questions) = request.content
    else { return nil }
    return questions
  }

  private static func answersAtOnce(_ questions: [AgentQuestion]) -> Bool {
    questions.count == 1 && !questions[0].allowsMultipleChoices
  }

  private static func canChoose(in question: AgentQuestion, kinds: Set<AgentAnswerKind>) -> Bool {
    kinds.contains(question.allowsMultipleChoices ? .chooseOptions : .chooseOption)
  }

  private static func isChosen(_ option: Int, in choice: AgentQuestionAnswer?) -> Bool {
    switch choice {
    case .option(let chosen): chosen == option
    case .options(let chosen): chosen.contains(option)
    case .text, nil: false
    }
  }
}
