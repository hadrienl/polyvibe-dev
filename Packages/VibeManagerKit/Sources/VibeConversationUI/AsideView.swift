import AppKit
import SwiftUI
import VibeApplication
import VibePresentation

/// An aside's messages and its field (#677), drawn in the session's theme: the same in the popover
/// and in the floating window.
public struct AsideView: View {
  @Bindable var conversation: AsideConversation
  let agentName: String
  let theme: ConversationTheme
  let appearance: ConversationAppearance
  /// Why nothing can be asked: shown in place of the field.
  let unavailable: Text?
  /// Escape in the field.
  let leave: () -> Void
  @FocusState private var isFocused: Bool

  public init(
    conversation: AsideConversation, agentName: String, theme: ConversationTheme,
    appearance: ConversationAppearance, unavailable: Text?, leave: @escaping () -> Void
  ) {
    self.conversation = conversation
    self.agentName = agentName
    self.theme = theme
    self.appearance = appearance
    self.unavailable = unavailable
    self.leave = leave
  }

  public var body: some View {
    VStack(spacing: 0) {
      if conversation.messages.isEmpty {
        Text(
          "Ask what you need to decide. The aside knows the whole session, and nothing said here goes back to it.",
          bundle: .module
        )
        .font(theme.interfaceFont(size: appearance.textSize.scaled(12.5)))
        .foregroundStyle(theme.secondaryText.color)
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        messages
      }
      if let unavailable {
        unavailable
          .font(theme.interfaceFont(size: appearance.textSize.scaled(12.5)))
          .foregroundStyle(theme.secondaryText.color)
          .multilineTextAlignment(.center)
          .padding(12)
          .frame(maxWidth: .infinity)
      } else {
        composer
      }
    }
    .background(theme.background.color)
    .environment(\.conversationTheme, theme)
    .environment(\.conversationAppearance, appearance)
    .environment(\.colorScheme, theme.colorScheme)
    .onChange(of: conversation.focusRequest, initial: true) { isFocused = true }
    .onAppear { conversation.seen() }
  }

  private var messages: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        ForEach(conversation.messages) { message in
          switch message.author {
          case .user:
            VStack(alignment: .trailing, spacing: 4) {
              if let quote = message.quote {
                Text(verbatim: ReplyHeader.oneLine(quote.excerpt))
                  .font(theme.interfaceFont(size: appearance.textSize.scaled(11)))
                  .foregroundStyle(theme.secondaryText.color)
                  .lineLimit(1)
                  .truncationMode(.tail)
              }
              UserPromptView(text: message.text, attachments: [], date: nil, isEcho: false)
            }
          case .agent:
            AgentTextView(text: message.text)
          }
        }
        if conversation.isAnswering, conversation.messages.last?.author == .user {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel(Text("The aside is answering", bundle: .module))
        }
        if let failure = conversation.failure {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label {
              Text(verbatim: failure).textSelection(.enabled)
            } icon: {
              Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(theme.warning.color)
            Spacer(minLength: 0)
            Button {
              conversation.retry()
            } label: {
              Text("Try Again", bundle: .module)
            }
            .disabled(unavailable != nil)
          }
          .font(theme.interfaceFont(size: appearance.textSize.scaled(12)))
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .defaultScrollAnchor(.bottom)
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let quote = conversation.quote {
        ReplyQuoteBar(quote: quote, agentName: agentName) { conversation.quote = nil }
      }
      HStack(alignment: .bottom, spacing: 8) {
        TextField(text: $conversation.draft, axis: .vertical) {
          Text("Ask about this session…", bundle: .module)
        }
        .textFieldStyle(.plain)
        .lineLimit(1...6)
        .font(theme.messageFont(size: appearance.textSize.pointSize))
        .foregroundStyle(theme.text.color)
        .focused($isFocused)
        .accessibilityLabel(Text("Question to the aside", bundle: .module))
        .accessibilityIdentifier("aside-field")
        .onKeyPress(.return, phases: .down) { press in
          guard press.modifiers.isDisjoint(with: [.shift, .option]),
            !PromptComposer.isComposingText
          else { return .ignored }
          conversation.send()
          return .handled
        }
        .onKeyPress(.escape) {
          guard !PromptComposer.isComposingText else { return .ignored }
          leave()
          return .handled
        }
        sendButton
      }
    }
    .padding(10)
    .background(theme.raised.color, in: RoundedRectangle(cornerRadius: theme.layout.innerRadius))
    .overlay(
      RoundedRectangle(cornerRadius: theme.layout.innerRadius).stroke(theme.border.color)
    )
    .padding(10)
  }

  private var sendButton: some View {
    let isAnswering = conversation.isAnswering
    return Button {
      if isAnswering { conversation.stop() } else { conversation.send() }
    } label: {
      Image(systemName: isAnswering ? "stop.fill" : "arrow.up")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(theme.onAccent.color)
        .frame(width: 24, height: 24)
        .background(theme.accent.color, in: Circle())
    }
    .buttonStyle(.plain)
    .opacity(isAnswering || conversation.canSend ? 1 : 0.4)
    .disabled(!isAnswering && !conversation.canSend)
    .accessibilityLabel(
      isAnswering
        ? Text("Stop the Aside", bundle: .module) : Text("Send", bundle: .module)
    )
    .accessibilityIdentifier("aside-send")
  }
}

/// « Aside », beside « Reply »: opens the aside with the passage quoted (#677).
struct AsideLabel: View {
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  static let symbol = "bubble.left.and.text.bubble.right"

  var body: some View {
    Label {
      Text(
        "Aside", bundle: .module,
        comment: "On a message: asks about it in a conversation beside the session's (#677).")
    } icon: {
      Image(systemName: Self.symbol)
    }
    .font(theme.interfaceFont(size: appearance.textSize.scaled(11), weight: .medium))
    .foregroundStyle(theme.secondaryText.color)
    .contentShape(Rectangle())
  }
}

struct AsideButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      AsideLabel()
    }
    .buttonStyle(.plain)
    .pointingHand()
  }
}

/// « Talk It Over in an Aside », under what the agent asks: the request stays as it is (#677).
struct RequestAsideButton: View {
  let model: ConversationModel
  let request: ConversationRequest
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    if model.offersAside {
      Button {
        model.openAside?(nil, request.request.id)
      } label: {
        Label {
          Text("Talk It Over in an Aside", bundle: .module)
        } icon: {
          Image(systemName: AsideLabel.symbol)
        }
        .font(theme.interfaceFont(size: appearance.textSize.scaled(12)))
      }
      .buttonStyle(.plain)
      .foregroundStyle(theme.accent.color)
      .pointingHand()
      .accessibilityIdentifier("request-aside")
    }
  }
}
