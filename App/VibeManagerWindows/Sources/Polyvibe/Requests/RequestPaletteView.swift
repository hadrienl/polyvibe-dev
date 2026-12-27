#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  extension RequestPalettePresentation {
    /// Alt+Shift+P: the cards take the keyboard, on their first button. Folded until now, they are
    /// made just after it is pressed.
    fileprivate func takesKeyboard(_ element: NativeInput.Element) {
      RequestPaletteFocus.shared.cards = element
      RequestPaletteFocus.shared.follow(model)
    }

    /// The same for the card of the conversation, when the palette has none (#886). An ask made
    /// before it came is not for it: a request that arrives never takes the keyboard.
    fileprivate func takesKeyboardInConversation(_ element: NativeInput.Element) {
      RequestPaletteFocus.shared.conversation = element
      RequestPaletteFocus.shared.follow(model, sinceNow: true)
    }
  }

  @MainActor
  private final class RequestPaletteFocus {
    static let shared = RequestPaletteFocus()
    weak var cards: NativeInput.Element?
    weak var conversation: NativeInput.Element?
    private weak var model: AppModel?
    private var watch: ModelWatch<Int>?
    /// The last ask answered; the launch's own value is not one.
    private var answered = 0

    func follow(_ model: AppModel, sinceNow: Bool = false) {
      self.model = model
      if sinceNow { answered = max(answered, model.requestPaletteFocusRequest) }
      if watch != nil {
        take(model.requestPaletteFocusRequest)
        return
      }
      watch = ModelWatch({ model.requestPaletteFocusRequest }) { [weak self] in self?.take($0) }
    }

    /// The cards unfolded by the ask are made just after it. With none by then, it is over: kept,
    /// it would give a request that comes later the keyboard, and its next key an answer (#886).
    private func take(_ request: Int, attempts: Int = 5) {
      guard request > answered else { return }
      NativeHooks.afterDelay(seconds: 0.1) { [weak self] in
        guard let self, let model = self.model, request > self.answered else { return }
        guard let cards = model.pendingRequests.isEmpty ? self.conversation : self.cards else {
          if attempts > 1 {
            self.take(request, attempts: attempts - 1)
          } else {
            self.answered = request
          }
          return
        }
        self.answered = request
        NativeInput.focusFirst(in: cards)
      }
    }
  }

  /// The palette of requests as its view shows it.
  struct RequestPaletteSnapshot: Equatable {
    var cards: [RequestCardForm]
    var isCollapsed: Bool
    var outcome: String?

    @MainActor
    init(_ requests: RequestPalettePresentation) {
      cards = requests.cards
      isCollapsed = requests.isCollapsed
      outcome = requests.outcome?.text
    }
  }

  /// The requests of the sessions in the background, at the foot of the sidebar (#497), as the
  /// Mac's `RequestPalette`: only "Open Session" changes the session on screen.
  struct RequestPaletteView: View {
    let requests: RequestPalettePresentation
    @State var palette: ModelMirror<RequestPaletteSnapshot>

    init(requests: RequestPalettePresentation, palette: ModelMirror<RequestPaletteSnapshot>) {
      self.requests = requests
      _palette = State(wrappedValue: palette)
    }

    var body: some View {
      let shown = palette.value
      VStack(alignment: .leading, spacing: 6) {
        if !shown.cards.isEmpty {
          Hairline()
          if shown.isCollapsed {
            SymbolButton(
              RequestWording.waiting(shown.cards.count), symbol: .closed, look: .subtle,
              spoken: SpokenState.expanded(RequestWording.waiting(shown.cards.count), false)
            ) {
              requests.setCollapsed(false)
            }
          } else {
            HStack(spacing: 8) {
              SymbolView(.warning, size: 14, tone: .warning)
              Text(RequestWording.pendingRequests).font(.ui(.headline)).lineLimit(1)
              Text(String(shown.cards.count)).font(.ui(.caption)).foregroundColor(.secondaryText)
              Spacer()
              SymbolButton(RequestWording.fold, symbol: .open, look: .subtle, showsTitle: false) {
                requests.setCollapsed(true)
              }
            }
            .padding(.leading, 8)
            ScrollView {
              VStack(alignment: .leading, spacing: 8) {
                ForEach(shown.cards) { card in
                  RequestCardView(requests: requests, card: card)
                }
              }
            }
            .frame(height: 250)
            .inspect(.onCreate) { requests.takesKeyboard($0) }
          }
        }
        if let outcome = shown.outcome {
          Text(outcome).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
      }
      .padding(8)
    }
  }

  /// The request of the session on screen, above its composer (#886), as the Mac's conversation
  /// shows it: answered here, or in the agent's terminal, a button away.
  struct ConversationRequestView: View {
    let requests: RequestPalettePresentation
    let themes: DesktopConversationThemes
    @State var card: ModelMirror<RequestCardForm?>

    init(
      requests: RequestPalettePresentation, card: ModelMirror<RequestCardForm?>,
      themes: DesktopConversationThemes
    ) {
      self.requests = requests
      self.themes = themes
      _card = State(wrappedValue: card)
    }

    var body: some View {
      // Made anew for each request: a button that has the keyboard must never answer the next one.
      ForEach([card.value].compactMap { $0 }) { card in
        VStack(alignment: .leading, spacing: 0) {
          if Self.isLong(card) {
            ScrollView { content(card) }.frame(height: Self.longHeight)
          } else {
            content(card)
          }
        }
        .underConversation(themes, bottom: 4)
        .inspect(.onCreate) { requests.takesKeyboardInConversation($0) }
      }
    }

    private func content(_ card: RequestCardForm) -> some View {
      RequestCardView(requests: requests, card: card, isInConversation: true)
    }

    private static let longHeight = 280

    /// The room it takes over the composer, about: the drawer of terminals leaves it.
    static func height(of card: RequestCardForm?) -> Double {
      guard let card else { return 0 }
      return isLong(card) ? Double(longHeight) : 140 + 22 * Double(lines(of: card))
    }

    /// Whether it would leave no room for the conversation: it scrolls then, whole.
    private static func isLong(_ card: RequestCardForm) -> Bool { lines(of: card) > 8 }

    private static func lines(of card: RequestCardForm) -> Int {
      let texts = [card.subject].compactMap { $0 } + card.notes + card.questions.map(\.text)
      let options = card.questions.reduce(0) { count, question in
        count + question.options.reduce(0) { $0 + ($1.detail == nil ? 2 : 3) }
          + (question.preview == nil ? 0 : 6)
      }
      return texts.reduce(options) { $0 + $1.drawnLines }
    }
  }

  extension String {
    /// How many lines it takes, about, in the conversation's width.
    fileprivate var drawnLines: Int {
      split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + 1 + $1.count / 80 }
    }
  }

  /// One request: whose it is, what it asks, and the answers its CLI lets be given from here.
  struct RequestCardView: View {
    let requests: RequestPalettePresentation
    let card: RequestCardForm
    /// In its own conversation, it does not say whose it is, and the terminal is next door.
    var isInConversation = false
    @State private var showsDetails = false
    @State private var draft = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        if !isInConversation {
          HStack(spacing: 6) {
            Text(card.sessionName).font(.ui(.headline))
            Spacer()
            Text(card.received).font(.ui(.caption)).foregroundColor(.secondaryText)
          }
          caption(card.identity)
        }
        if let subagent = card.subagent { caption(subagent) }
        Text(card.title)
        if let subject = card.subject {
          if card.isSubjectCode {
            Text(subject).font(.ui(.scaled(.caption, design: .monospaced)))
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .surface(.window)
          } else {
            Text(subject)
          }
        }
        ForEach(card.notes, id: \.self) { caption($0) }
        if let details = card.details {
          SymbolButton(
            card.detailsTitle, symbol: showsDetails ? .open : .closed, look: .subtle,
            spoken: SpokenState.expanded(card.detailsTitle, showsDetails)
          ) {
            showsDetails.toggle()
          }
          if showsDetails {
            // In the conversation, the answers under it stay in the window.
            if isInConversation, details.drawnLines > 8 {
              ScrollView { self.details(details) }.frame(height: 150)
            } else {
              self.details(details)
            }
          }
        }
        ForEach(card.questions) { question($0) }
        if let title = card.sendTitle {
          SymbolButton(title, look: .accent) { requests.sendChoices(in: card.id) }
            .disabled(!card.canSend)
        }
        if let link = card.link {
          HStack(spacing: 6) {
            Button(link.title) { requests.model.openRequestLink(link.url, for: card.id) }
            caption(link.host)
            Spacer()
          }
        }
        if isInConversation {
          if card.isTerminalOnly {
            caption(TerminalWords.answeredInTerminalOnly)
          } else if let reason = card.reason {
            caption(reason)
          }
          // Side by side, but for the long titles of a plan.
          answers(aLine: card.answers.count > 3 ? 1 : 3)
          SymbolButton(
            TerminalWords.answerInTerminal, symbol: .terminal,
            look: card.isTerminalOnly ? .accent : .subtle
          ) { requests.openTerminal(for: card.id) }
        } else {
          if let reason = card.reason { caption(reason) }
          // Two by two: side by side where they are short, and never past the sidebar's edge.
          answers(aLine: 2)
          SymbolButton(card.openTitle, look: .subtle) { requests.model.openSession(for: card.id) }
        }
      }
      .padding(10)
      .card()
      .inspect(.onCreate) { NativeAccessibility.setLabel(card.accessibilityLabel, of: $0) }
    }

    private func details(_ text: String) -> some View {
      Text(text).font(.ui(.scaled(.caption, design: .monospaced)))
    }

    private func answers(aLine count: Int) -> some View {
      let answers = card.answers
      return ForEach(Array(stride(from: 0, to: answers.count, by: count)), id: \.self) { first in
        HStack(spacing: 8) {
          ForEach(Array(answers[first..<min(first + count, answers.count)])) { answer in
            answerButton(answer, isFirst: answer.id == answers[0].id)
          }
          Spacer()
        }
      }
    }

    private func answerButton(_ answer: RequestCardForm.Answer, isFirst: Bool) -> some View {
      SymbolButton(answer.title, look: isFirst ? .accent : .standard) {
        Shell.shared.environment.diagnostics.record(.interface, .debug, "ui.requestAnswered")
        requests.send(answer.answer, to: card.id)
      }
      .help(answer.help ?? answer.title)
      .disabled(card.isSending)
    }

    private func caption(_ text: String) -> some View {
      Text(text).font(.ui(.caption)).foregroundColor(.secondaryText)
    }

    private func question(_ question: RequestCardForm.Question) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        if let header = question.header { caption(header) }
        Text(question.text)
        ForEach(question.options) { option in
          Button(
            mark(option, in: question) + option.label,
            spoken: SpokenState.selected(option.label, option.isChosen)
          ) {
            requests.choose(option: option.id, ofQuestion: question.id, in: card.id)
          }
          .disabled(!question.canChoose || card.isSending)
          if let detail = option.detail { caption(detail) }
        }
        if let preview = question.preview {
          Text(preview).font(.ui(.scaled(.caption, design: .monospaced)))
        }
        if let written = question.writtenAnswer { Text("● " + written) }
        if question.offersText {
          if question.isWriting {
            HStack(spacing: 6) {
              TextField(RequestWording.yourAnswer, text: $draft) { element in
                NativeAccessibility.setLabel(
                  [RequestWording.yourAnswer, question.text].joined(separator: ", "),
                  of: element)
                NativeInput.observeKeys(of: element) { key in
                  guard key.isPlain else { return false }
                  switch key.name {
                  case .enter: if !key.isRepeat { submit(question) }
                  case .escape: requests.cancelWriting()
                  default: return false
                  }
                  return true
                }
                NativeHooks.afterDelay(seconds: 0.05) { NativeInput.focus(element) }
              }
              Button(RequestWording.send) { submit(question) }.disabled(card.isSending)
            }
          } else {
            Button(RequestWording.otherAnswer) {
              draft = ""
              requests.write(question: question.id, in: card.id)
            }
          }
        }
      }
    }

    private func submit(_ question: RequestCardForm.Question) {
      requests.submit(text: draft, question: question.id, in: card.id)
    }

    private func mark(
      _ option: RequestCardForm.Option, in question: RequestCardForm.Question
    ) -> String {
      if question.allowsMultipleChoices { return option.isChosen ? "☑ " : "☐ " }
      return option.isChosen ? "● " : "○ "
    }
  }
#endif
