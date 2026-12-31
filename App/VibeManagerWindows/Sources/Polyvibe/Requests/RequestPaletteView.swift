#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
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
        // Made already in a folded sidebar, they take nothing until it is unfolded.
        let cards = model.pendingRequests.isEmpty ? self.conversation : self.cards
        let isTaken = cards.map { NativeInput.focusFirst(in: $0) } ?? false
        if !isTaken, attempts > 1 {
          self.take(request, attempts: attempts - 1)
        } else {
          self.answered = request
        }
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
            HStack(spacing: 6) {
              SymbolView(.warning, size: 14, tone: .warning)
              Text(RequestWording.pendingRequests).font(.ui(.headline)).lineLimit(1)
              Text(String(shown.cards.count)).font(.ui(.caption)).foregroundColor(.secondaryText)
              Spacer()
              IconButton(name: RequestWording.fold, symbol: .open, side: Look.rowButton) {
                requests.setCollapsed(true)
              }
            }
            .padding(.leading, 4)
            UpToHeight(Self.mostHeight) {
              ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                  ForEach(shown.cards) { card in
                    RequestCardView(requests: requests, card: card)
                  }
                }
              }
            }
            .inspect(.onCreate) { requests.takesKeyboard($0) }
          }
        }
        if let outcome = shown.outcome {
          // Whole: what is to be done comes at its end.
          Text(outcome).font(.ui(.caption)).foregroundColor(.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(8)
    }

    /// The rest of the sidebar is its list's.
    private static let mostHeight = 312.0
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
          RequestCardView(
            requests: requests, card: card, isInConversation: true,
            height: Self.isLong(card) ? Self.longHeight : nil)
        }
        .underConversation(themes, bottom: 4)
        .inspect(.onCreate) { requests.takesKeyboardInConversation($0) }
      }
    }

    private static let longHeight = 300

    /// The room it takes over the composer, about: the drawer of terminals leaves it.
    static func height(of card: RequestCardForm?) -> Double {
      guard let card else { return 0 }
      guard !isLong(card) else { return Double(longHeight) }
      // Its margins, its title and the line of its answers, then what is between them.
      var height = 122 + 22 * Double(lines(of: card))
      if card.isSubjectCode { height += 26 }
      if card.details != nil { height += 40 }
      if card.reason != nil || card.isTerminalOnly { height += 26 }
      if card.answers.count > 3 { height += 40 * Double(card.answers.count) }
      if card.answers.count == 3 { height += 44 }
      if card.offersAside { height += 44 }
      return height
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
    /// The card's, when it is too tall to be shown whole: it scrolls inside its outline.
    var height: Int?
    @State private var showsDetails = false
    @State private var draft = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        if let height, card.answers.count <= 3 {
          // The answers stay in sight under what scrolls.
          ScrollView { asked.padding(16) }.frame(height: height - answersHeight)
          Hairline()
          conversationAnswers.padding(.horizontal, 16).padding(.vertical, 12)
        } else if let height {
          ScrollView { content }.frame(height: height)
        } else {
          content
        }
      }
      .card()
      .inspect(.onCreate) { NativeAccessibility.setLabel(card.accessibilityLabel, of: $0) }
    }

    /// The room of what does not scroll: a line of buttons, the terminal's under three answers, and
    /// the reason over them.
    private var answersHeight: Int {
      58 + (card.answers.count == 3 ? 44 : 0) + (card.reason != nil || card.isTerminalOnly ? 26 : 0)
        + (card.offersAside ? 44 : 0)
    }

    private var content: some View {
      VStack(alignment: .leading, spacing: isInConversation ? 10 : 8) {
        asked
        if isInConversation {
          conversationAnswers
        } else {
          if let title = card.sendTitle { sendButton(title) }
          if let reason = card.reason { caption(reason) }
          // Two by two: side by side where they are short, and never past the sidebar's edge.
          answers(aLine: 2)
          SymbolButton(card.openTitle, look: .subtle) { requests.model.openSession(for: card.id) }
            .padding(.leading, -Look.buttonInset)
        }
      }
      .padding(isInConversation ? 16 : 12)
      // Across what holds it, however short its words.
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whose it is and what it asks, without its answers.
    private var asked: some View {
      VStack(alignment: .leading, spacing: isInConversation ? 10 : 8) {
        if !isInConversation {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(card.sessionName).font(.ui(.headline)).lineLimit(1)
              Spacer()
              caption(card.received).lineLimit(1)
            }
            caption(card.identity)
          }
        }
        if let subagent = card.subagent { caption(subagent) }
        HStack(spacing: 8) {
          SymbolView(Symbol(request: card.symbolName), tone: .warning)
          Text(card.title).font(.ui(.headline)).foregroundColor(.warningText)
        }
        if let subject = card.subject {
          if card.isSubjectCode { CodeBox(text: subject) } else { Text(subject) }
        }
        ForEach(card.notes, id: \.self) { caption($0) }
        if let details = card.details {
          SymbolButton(
            card.detailsTitle, symbol: showsDetails ? .open : .closed, look: .subtle,
            spoken: SpokenState.expanded(card.detailsTitle, showsDetails)
          ) {
            showsDetails.toggle()
          }
          .padding(.leading, -Look.buttonInset)
          if showsDetails {
            // In the conversation, the answers under it stay in the window.
            if isInConversation, details.drawnLines > 8 {
              ScrollView { CodeBox(text: details) }.frame(height: 150)
            } else {
              CodeBox(text: details)
            }
          }
        }
        ForEach(card.questions) { question($0) }
        if let link = card.link {
          HStack(spacing: 8) {
            SymbolButton(link.title, symbol: .link) {
              requests.model.openRequestLink(link.url, for: card.id)
            }
            caption(link.host)
            Spacer()
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var conversationAnswers: some View {
      VStack(alignment: .leading, spacing: 10) {
        if card.isTerminalOnly {
          caption(TerminalWords.answeredInTerminalOnly)
        } else if let reason = card.reason {
          caption(reason)
        }
        if card.isTerminalOnly {
          terminalButton(.accent)
        } else if card.answers.isEmpty, let title = card.sendTitle {
          HStack(spacing: 8) {
            sendButton(title)
            Spacer()
            terminalButton(.subtle)
          }
        } else if card.answers.isEmpty || card.answers.count > 3 {
          if let title = card.sendTitle { sendButton(title) }
          // One a line, for the long titles of a plan.
          answers(aLine: 1)
          terminalButton(.subtle).padding(.leading, -Look.buttonInset)
        } else {
          if let title = card.sendTitle { sendButton(title) }
          // The terminal at the end of the answers' line, or under three: they fill it.
          HStack(spacing: 8) {
            ForEach(card.answers) { answer in
              answerButton(answer, isFirst: answer.id == card.answers[0].id)
            }
            Spacer()
            if card.answers.count < 3 { terminalButton(.subtle) }
          }
          if card.answers.count == 3 {
            terminalButton(.subtle).padding(.leading, -Look.buttonInset)
          }
        }
        if card.offersAside {
          SymbolButton(AsidePane.requestTitle, symbol: .aside, look: .subtle) {
            // Once the press is over: the aside takes the keyboard.
            NativeHooks.afterIdle { requests.talkOver(card) }
          }
          .padding(.leading, -Look.buttonInset)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sendButton(_ title: String) -> some View {
      SymbolButton(title, look: .accent) { requests.sendChoices(in: card.id) }
        .disabled(!card.canSend)
    }

    private func terminalButton(_ look: ButtonLook) -> some View {
      SymbolButton(TerminalWords.answerInTerminal, symbol: .terminal, look: look) {
        requests.openTerminal(for: card.id)
      }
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
        requests.send(answer.answer, to: card.id)
      }
      .help(answer.help ?? answer.title)
      .disabled(card.isSending)
    }

    private func caption(_ text: String) -> some View {
      Text(text).font(.ui(.caption)).foregroundColor(.secondaryText)
    }

    private func question(_ question: RequestCardForm.Question) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          if let header = question.header { caption(header) }
          Text(question.text)
        }
        VStack(alignment: .leading, spacing: 2) {
          ForEach(question.options) { option in
            RequestOptionRow(
              option: option,
              mark: FloatingPanelForm.Button.Mark(
                isChosen: option.isChosen, allowsMultipleChoices: question.allowsMultipleChoices)
            ) {
              requests.choose(option: option.id, ofQuestion: question.id, in: card.id)
            }
            .disabled(!question.canChoose || card.isSending)
          }
        }
        if let preview = question.preview { CodeBox(text: preview) }
        if let written = question.writtenAnswer {
          HStack(spacing: 8) {
            SymbolView(.radioChosen, tone: .accent)
            Text(written)
          }
        }
        if question.offersText {
          if question.isWriting {
            HStack(spacing: 8) {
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
              SymbolButton(RequestWording.send, look: .accent) { submit(question) }
                .disabled(card.isSending)
            }
          } else {
            SymbolButton(RequestWording.otherAnswer, symbol: .edit, look: .subtle) {
              draft = ""
              requests.write(question: question.id, in: card.id)
            }
            .padding(.leading, -Look.buttonInset)
          }
        }
      }
    }

    private func submit(_ question: RequestCardForm.Question) {
      requests.submit(text: draft, question: question.id, in: card.id)
    }
  }

  /// An option of a question, across the card: its mark, its words, and what is said of it.
  private struct RequestOptionRow: View {
    let option: RequestCardForm.Option
    let mark: FloatingPanelForm.Button.Mark
    let choose: @MainActor @Sendable () -> Void

    var body: some View {
      let (option, mark) = (option, mark)
      FiniteWidth {
        SwiftCrossUI.Button(action: choose) {
          HStack(spacing: 10) {
            SymbolView(Symbol(mark: mark), tone: option.isChosen ? .accent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(option.label)
              if let detail = option.detail {
                Text(detail).font(.ui(.caption)).foregroundColor(.secondaryText)
              }
            }
            Spacer()
          }
          .frame(maxWidth: .infinity, minHeight: 20)
        }
        .inspect([.onCreate, .afterUpdate]) { button in
          NativeLook.apply(.subtle, to: button)
          NativeAccessibility.setLabel(
            SpokenState.selected(
              [option.label, option.detail].compactMap { $0 }.joined(separator: ", "),
              option.isChosen),
            of: button)
        }
        .background(option.isChosen ? Color.chosenRow : Color.clear)
        .cornerRadius(Look.chosenRowRadius)
      }
    }
  }
#endif
