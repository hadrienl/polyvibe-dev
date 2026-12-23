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
  }

  @MainActor
  private final class RequestPaletteFocus {
    static let shared = RequestPaletteFocus()
    weak var cards: NativeInput.Element?
    private var watch: ModelWatch<Int>?
    /// The last ask answered; the launch's own value is not one.
    private var answered = 0

    func follow(_ model: AppModel) {
      if watch != nil {
        take(model.requestPaletteFocusRequest)
        return
      }
      watch = ModelWatch({ model.requestPaletteFocusRequest }) { [weak self] in self?.take($0) }
    }

    private func take(_ request: Int) {
      guard request > answered else { return }
      NativeHooks.afterDelay(seconds: 0.1) { [weak self] in
        guard let self, let cards = self.cards else { return }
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
          Divider()
          if shown.isCollapsed {
            Button(
              "▴ " + RequestWording.waiting(shown.cards.count),
              spoken: SpokenState.expanded(RequestWording.waiting(shown.cards.count), false)
            ) {
              requests.setCollapsed(false)
            }
          } else {
            HStack(spacing: 8) {
              Text(RequestWording.pendingRequests + " " + String(shown.cards.count))
                .font(.ui(.headline)).foregroundColor(.warningText)
              Spacer()
              Button("▾", spoken: RequestWording.fold) { requests.setCollapsed(true) }
            }
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                ForEach(shown.cards) { card in
                  RequestCardView(requests: requests, card: card)
                }
              }
            }
            .frame(height: 300)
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

  /// One request: whose it is, what it asks, and the answers its CLI lets be given from here.
  struct RequestCardView: View {
    let requests: RequestPalettePresentation
    let card: RequestCardForm
    @State private var showsDetails = false
    @State private var draft = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text(card.sessionName).font(.ui(.headline))
          Spacer()
          Text(card.received).font(.ui(.caption)).foregroundColor(.secondaryText)
        }
        caption(card.identity)
        if let subagent = card.subagent { caption(subagent) }
        Text(card.title).foregroundColor(.warningText)
        if let subject = card.subject {
          if card.isSubjectCode {
            Text(subject).font(.ui(.system(.callout, design: .monospaced)))
          } else {
            Text(subject)
          }
        }
        ForEach(card.notes, id: \.self) { caption($0) }
        if let details = card.details {
          Button(
            (showsDetails ? "▾ " : "▸ ") + card.detailsTitle,
            spoken: SpokenState.expanded(card.detailsTitle, showsDetails)
          ) {
            showsDetails.toggle()
          }
          if showsDetails {
            Text(details).font(.ui(.system(.caption, design: .monospaced)))
          }
        }
        ForEach(card.questions) { question($0) }
        if let title = card.sendTitle {
          Button(title) { requests.sendChoices(in: card.id) }.disabled(!card.canSend)
        }
        if let link = card.link {
          HStack(spacing: 6) {
            Button(link.title) { requests.model.openRequestLink(link.url, for: card.id) }
            caption(link.host)
            Spacer()
          }
        }
        if let reason = card.reason { caption(reason) }
        ForEach(card.answers) { answer in
          Button(answer.title) { requests.send(answer.answer, to: card.id) }
            .help(answer.help ?? answer.title)
            .disabled(card.isSending)
        }
        Button(card.openTitle) { requests.model.openSession(for: card.id) }
      }
      .padding(8)
      .inspect(.onCreate) { NativeAccessibility.setLabel(card.accessibilityLabel, of: $0) }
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
          Text(preview).font(.ui(.system(.caption, design: .monospaced)))
        }
        if let written = question.writtenAnswer { Text("● " + written) }
        if question.offersText {
          if question.isWriting {
            HStack(spacing: 6) {
              TextField(RequestWording.yourAnswer, text: $draft)
                .inspect(.onCreate) { element in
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
