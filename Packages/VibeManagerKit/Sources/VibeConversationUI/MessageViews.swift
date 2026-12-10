import AppKit
import SwiftUI
import VibeApplication
import VibePresentation

/// What the user sent: a bubble on the right, or a line with a mark, as the settings say. The
/// files that came with it under it (#209).
struct UserPromptView: View {
  /// As the agent read it: the paths the composer joined are shown as attachments instead.
  let text: String
  let attachments: [MessageAttachment]
  let date: Date?
  var isEcho = false
  /// The agent's name, for the passage a reply quotes (#565).
  var agentName = ""
  /// Brings the passage this reply quotes into view; `nil` where it cannot be shown.
  var showQuote: ((ReplyQuote) -> Void)?
  /// Replies to this message; `nil` where it cannot be replied to — a prompt on its way.
  var reply: ((String) -> Void)?
  /// Asks about this message in the aside (#677), where there is one.
  var aside: ((String) -> Void)?
  /// The replies to this message, and what brings one into view.
  var replies: [String] = []
  var showReply: ((String) -> Void)?
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance
  @State private var isHovered = false

  private var bubbleRadius: Double { theme.layout.bubbleRadius }

  var body: some View {
    let size = appearance.textSize.pointSize
    // Without the paths that became attachments; an echo's text never holds them.
    // A reply shows the passage it quotes over the user's own words (#565).
    let (quote, shown) = ReplyLinks.shown(text, attachments: attachments)
    Group {
      if appearance.userMessageStyle == .bubbles {
        HStack {
          Spacer(minLength: 80)
          VStack(alignment: .trailing, spacing: 6) {
            if !shown.isEmpty || quote != nil {
              VStack(alignment: .leading, spacing: 6) {
                if let quote { header(quote, color: theme.bubbleText) }
                if !shown.isEmpty { content(shown, size: size) }
              }
              .padding(.horizontal, 14)
              .padding(.vertical, 10)
              .background(theme.bubble.color)
              .clipShape(
                UnevenRoundedRectangle(
                  topLeadingRadius: bubbleRadius, bottomLeadingRadius: bubbleRadius,
                  bottomTrailingRadius: min(4, bubbleRadius), topTrailingRadius: bubbleRadius)
              )
              .overlay {
                if let border = theme.bubbleBorder {
                  UnevenRoundedRectangle(
                    topLeadingRadius: bubbleRadius, bottomLeadingRadius: bubbleRadius,
                    bottomTrailingRadius: min(4, bubbleRadius), topTrailingRadius: bubbleRadius
                  ).stroke(border.color, lineWidth: 1.5)
                }
              }
              .modifier(SpokenPrompt(text: shown))
            }
            if !attachments.isEmpty {
              AttachmentStrip(attachments: attachments, alignment: .trailing)
            }
            HStack(spacing: 8) {
              replyButton
              repliesButton
              MessageTime(date: date, tooltipSide: Self.tooltipSide(.bubbles))
            }
          }
          // Files without text: the heading VoiceOver goes to is the group of them.
          .modifier(EmptyPromptHeading(isEmpty: shown.isEmpty))
        }
      } else {
        HStack(alignment: .top, spacing: 12) {
          RoundedRectangle(cornerRadius: 1.5).fill(theme.accent.color).frame(width: 3)
          VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
              Text("You", bundle: .module)
                .font(theme.interfaceFont(size: size * 0.78, weight: .semibold))
                .foregroundStyle(theme.secondaryText.color)
              if let quote { header(quote, color: theme.text) }
              if !shown.isEmpty { content(shown, size: size) }
            }
            .modifier(SpokenPrompt(text: shown))
            if !attachments.isEmpty {
              AttachmentStrip(attachments: attachments).padding(.top, 4)
            }
            HStack(spacing: 8) {
              MessageTime(date: date, tooltipSide: Self.tooltipSide(.lines))
              repliesButton
              replyButton
            }
          }
          Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
      }
    }
    .opacity(isEcho ? 0.55 : 1)
    .onHover { isHovered = $0 }
    .contextMenu {
      Button {
        copy(text)
      } label: {
        Text("Copy Message", bundle: .module)
      }
      if let reply, !shown.isEmpty {
        Button {
          reply(shown)
        } label: {
          Text("Reply", bundle: .module)
        }
      }
      if let aside, !shown.isEmpty { AsideMenuItem { aside(shown) } }
    }
  }

  /// The passage a reply quotes, on top of its text.
  private func header(_ quote: ReplyQuote, color: ThemeColor) -> some View {
    ReplyHeader(quote: quote, agentName: agentName, foreground: color) { showQuote?(quote) }
      .disabled(showQuote == nil)
  }

  @ViewBuilder
  private var repliesButton: some View {
    if let showReply, !replies.isEmpty {
      RepliesButton(replies: replies, show: showReply)
    }
  }

  /// « Reply », beside the time while the pointer is over the message (#565).
  @ViewBuilder
  private var replyButton: some View {
    if let reply {
      let shown = ReplyLinks.shown(text, attachments: attachments).message
      if isHovered, !shown.isEmpty {
        HStack(spacing: 8) {
          ReplyButton { reply(shown) }
          if let aside { AsideButton { aside(shown) } }
        }
      } else {
        // Its room only: a button on every message, hidden, cost as much to build as the rest of
        // the message, which a drag in the overview does for several at every frame (#567). Its
        // menu's « Reply » is VoiceOver's.
        HStack(spacing: 8) {
          ReplyLabel()
          if aside != nil { AsideLabel() }
        }
        .hidden().accessibilityHidden(true)
      }
    }
  }

  /// Where its time opens the full date: towards the conversation's middle, from a bubble on the
  /// trailing side or a line on the leading one.
  static func tooltipSide(_ style: ConversationAppearance.UserMessageStyle) -> TooltipSide {
    style == .bubbles ? .leading : .trailing
  }

  private func content(_ shown: String, size: Double) -> some View {
    // Part of the conversation's selection, from one message to the next (#381).
    SegmentView(
      content: .plain(
        shown,
        color: appearance.userMessageStyle == .bubbles ? theme.bubbleText : theme.text),
      markdown: shown, hugsText: true
    )
    .modifier(MessageSelectionScope())
  }
}

/// A prompt of files alone, as VoiceOver reads it: a heading, « You », holding them.
private struct EmptyPromptHeading: ViewModifier {
  let isEmpty: Bool

  func body(content: Content) -> some View {
    if isEmpty {
      content
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("You", bundle: .module))
        .accessibilityAddTraits(.isHeader)
    } else {
      content
    }
  }
}

/// The text of a prompt as VoiceOver reads it: one element, a heading. Its attachments are
/// elements of their own.
private struct SpokenPrompt: ViewModifier {
  let text: String

  func body(content: Content) -> some View {
    content
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      .accessibilityLabel(
        text.isEmpty ? Text("You", bundle: .module) : Text("You said: \(text)", bundle: .module))
  }
}

/// What the agent answered, in full width, and the button that reads it aloud (#357).
struct AgentTextView: View {
  let text: String
  /// The answer's entry: the audio mode reads it under the same identifier, and two answers alike
  /// are not both read.
  var id: String?
  /// `nil` before macOS 15, or in a sub-agent's result: no button.
  var readAloud: ReadAloudController?
  /// When it was said: shown under it, beside the button (#458).
  var date: Date?
  /// The replies to it (#565), and what brings one into view.
  var replies: [String] = []
  var showReply: ((String) -> Void)?
  /// Replies to the whole answer, from its menu: the keyboard's and VoiceOver's way (#565).
  var reply: ((String) -> Void)?
  /// Asks about the whole answer in the aside (#677), from its menu.
  var aside: ((String) -> Void)?
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      MarkdownView(text: text)
        .contextMenu {
          Button {
            copy(text)
          } label: {
            Text("Copy Message", bundle: .module)
          }
          if let reply {
            Button {
              reply(text)
            } label: {
              Text("Reply", bundle: .module)
            }
          }
          if let aside { AsideMenuItem { aside(text) } }
          if let readAloud {
            let isReading = readAloud.isReading(id ?? text)
            Button {
              toggleReading(text, id: id ?? text, with: readAloud) { openSettings() }
            } label: {
              isReading
                ? Text("Stop Reading", bundle: .module) : Text("Read Aloud", bundle: .module)
            }
          }
        }
      if readAloud != nil || date != nil || !replies.isEmpty {
        HStack(spacing: 8) {
          if let readAloud {
            ReadAloudButton(text: text, id: id ?? text, readAloud: readAloud) { openSettings() }
          }
          MessageTime(date: date, tooltipSide: .trailing)
          if let showReply, !replies.isEmpty {
            RepliesButton(replies: replies, show: showReply)
          }
        }
      }
    }
  }
}

/// « Ask in an Aside », in a message's menu: the keyboard's and VoiceOver's way (#677).
private struct AsideMenuItem: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text("Ask in an Aside", bundle: .module)
    }
  }
}

/// Reads an answer aloud, or stops it while it is read. Without its model, Settings shows where
/// it is downloaded.
@MainActor
private func toggleReading(
  _ text: String, id: String, with readAloud: ReadAloudController, showSettings: () -> Void
) {
  if readAloud.isReading(id) {
    readAloud.stop()
  } else {
    readAloud.read(text, id: id)
    if !readAloud.isModelInstalled { showSettings() }
  }
}

/// ▶ under an answer: reads it aloud, or stops it while it is read.
private struct ReadAloudButton: View {
  let text: String
  let id: String
  let readAloud: ReadAloudController
  let showSettings: () -> Void
  @Environment(\.conversationTheme) private var theme

  var body: some View {
    let isReading = readAloud.isReading(id)
    Button {
      toggleReading(text, id: id, with: readAloud, showSettings: showSettings)
    } label: {
      Group {
        if readAloud.isLoading(id) {
          ProgressView().controlSize(.mini)
        } else {
          Image(systemName: isReading ? "stop.fill" : "play.fill")
        }
      }
      .font(.system(size: 9, weight: .semibold))
      .foregroundStyle(isReading ? theme.onAccent.color : theme.secondaryText.color)
      .frame(width: 22, height: 22)
      .background(isReading ? theme.accent.color : theme.surface.color, in: Circle())
      .overlay(Circle().stroke(isReading ? Color.clear : theme.border.color))
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      isReading ? Text("Stop Reading", bundle: .module) : Text("Read Aloud", bundle: .module)
    )
    .instantTooltip(
      isReading ? Text("Stop Reading", bundle: .module) : Text("Read Aloud", bundle: .module))
  }
}

/// The agent's reasoning, folded. When its provider keeps the text to itself, the row says so and
/// does not unfold: it never promises what it does not have.
struct ReasoningRow: View {
  let id: String
  let text: String?
  let model: ConversationModel
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    let _ = model.toggleRevision
    let isExpanded = model.isExpanded(id: id, default: false)
    let size = appearance.textSize.pointSize * 0.86
    VStack(alignment: .leading, spacing: 6) {
      Button {
        if text != nil { model.setExpanded(!isExpanded, for: id) }
      } label: {
        HStack(spacing: 8) {
          if text != nil {
            Image(systemName: "chevron.right")
              .font(.system(size: size * 0.75, weight: .semibold))
              .rotationEffect(.degrees(isExpanded ? 90 : 0))
          }
          Image(systemName: "lightbulb")
          if text == nil {
            Text("Reasoning not shared by the agent", bundle: .module)
          } else {
            Text("Reasoning", bundle: .module)
          }
        }
        .font(theme.interfaceFont(size: size))
        .foregroundStyle(theme.secondaryText.color)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(text == nil)
      .accessibilityValue(
        text == nil
          ? Text(verbatim: "")
          : isExpanded ? Text("expanded", bundle: .module) : Text("collapsed", bundle: .module))
      if isExpanded, let text {
        HStack(alignment: .top, spacing: 10) {
          Rectangle().fill(theme.border.color).frame(width: 2)
          MarkdownView(text: text)
            .opacity(0.85)
        }
        .padding(.leading, 18)
      }
    }
  }
}

/// Something that happened to the conversation rather than in it.
struct NoticeRow: View {
  let notice: ConversationNotice
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    let size = appearance.textSize.pointSize * 0.82
    Group {
      switch notice {
      case .chapter(let name, let date):
        HStack(spacing: 10) {
          line
          Text(
            verbatim: date.map { "\(name) · \($0.formatted(date: .abbreviated, time: .shortened))" }
              ?? name
          )
          .fixedSize()
          line
        }
      case .accountLimit(let previous, let next, let resetsAt, _):
        // The session moved on by itself (#600): said where it did, and why, in one line that
        // may wrap — the names and the date do not fit beside two rules.
        HStack(spacing: 10) {
          line
          Label {
            Self.accountLimitText(previous: previous, next: next, resetsAt: resetsAt)
              .multilineTextAlignment(.center)
          } icon: {
            Image(systemName: "arrow.triangle.swap")
          }
          .fixedSize(horizontal: false, vertical: true)
          .layoutPriority(1)
          line
        }
      case .interrupted:
        centered(Text("Interrupted", bundle: .module), symbol: "stop.circle")
      case .compacted:
        centered(
          Text("Context compacted", bundle: .module), symbol: "arrow.down.right.and.arrow.up.left")
      case .olderFormat:
        centered(
          Text("This transcript is too old to show the agent's tools.", bundle: .module),
          symbol: "clock.arrow.circlepath")
      case .command(let command):
        leading(Text(verbatim: command), symbol: "command", monospaced: true)
      case .shell(let run):
        // Shown by the conversation as a block of its own.
        leading(Text(verbatim: "! " + run.command), symbol: "terminal", monospaced: true)
      case .error(let text):
        leading(Text(verbatim: text), symbol: "exclamationmark.triangle.fill", color: theme.failure)
      case .information(let text):
        leading(Text(verbatim: text), symbol: "info.circle")
      }
    }
    .font(theme.interfaceFont(size: size))
    .foregroundStyle(theme.secondaryText.color)
  }

  private var line: some View {
    Rectangle().fill(theme.border.color).frame(height: 1)
  }

  /// “Claude Code reached its limit (resets Fri 28 Nov, 13:39), continuing with Codex”.
  static func accountLimitText(previous: String, next: String, resetsAt: Date?) -> Text {
    guard let resetsAt else {
      return Text(
        "\(previous) reached its limit, continuing with \(next)", bundle: .module,
        comment:
          "A line of the conversation: the agent whose account reached its limit, then the agent the session goes on with."
      )
    }
    let reset = resetsAt.formatted(
      .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    return Text(
      "\(previous) reached its limit (resets \(reset)), continuing with \(next)", bundle: .module,
      comment:
        "A line of the conversation: the agent whose account reached its limit, when the limit lifts (“Fri 28 Nov, 13:39”), then the agent the session goes on with."
    )
  }

  private func centered(_ text: Text, symbol: String) -> some View {
    HStack(spacing: 10) {
      line
      Label {
        text
      } icon: {
        Image(systemName: symbol)
      }
      .fixedSize()
      line
    }
  }

  private func leading(
    _ text: Text, symbol: String, monospaced: Bool = false, color: ThemeColor? = nil
  ) -> some View {
    Label {
      text
        .font(
          monospaced
            ? theme.codeFont(size: appearance.textSize.pointSize * 0.82)
            : theme.interfaceFont(size: appearance.textSize.pointSize * 0.82)
        )
        .textSelection(.enabled)
    } icon: {
      Image(systemName: symbol)
    }
    .foregroundStyle((color ?? theme.secondaryText).color)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

@MainActor
func copy(_ text: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(text, forType: .string)
}

/// The time a message was sent, small under it, and its full date in a tooltip (#458). Nothing for
/// a message without a date. Not part of the conversation's selection: a copy takes the messages
/// alone.
struct MessageTime: View {
  let date: Date?
  /// Where the full date opens: towards the conversation's middle, inside the window.
  let tooltipSide: TooltipSide
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    if let date {
      Text(date, format: .dateTime.hour().minute())
        .font(theme.interfaceFont(size: appearance.textSize.pointSize * 0.7))
        .foregroundStyle(theme.secondaryText.color.opacity(0.8))
        .instantTooltip(Self.fullDate(date), side: tooltipSide)
    }
  }

  /// « Thursday, October 30, 2026 at 09:14:32 », as the locale writes it.
  static func fullDate(_ date: Date) -> String {
    date.formatted(date: .complete, time: .standard)
  }
}

/// Above the first message of a day: « Today », « Yesterday » or the date (#458).
struct DaySeparator: View {
  let day: Date
  /// Read again at midnight: « Today » becomes « Yesterday » on a conversation left open.
  let clock: CalendarClock
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    HStack(spacing: 10) {
      line
      Self.label(for: day, now: clock.now, calendar: clock.calendar)
        .font(theme.interfaceFont(size: appearance.textSize.pointSize * 0.72, weight: .medium))
        .foregroundStyle(theme.secondaryText.color)
        .fixedSize()
      line
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  private var line: some View {
    Rectangle().fill(theme.secondaryText.color.opacity(0.2)).frame(height: 1)
  }

  static func label(
    for day: Date, now: Date, calendar: Calendar
  ) -> Text {
    if calendar.isDate(day, inSameDayAs: now) { return Text("Today", bundle: .module) }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(day, inSameDayAs: yesterday)
    {
      return Text("Yesterday", bundle: .module)
    }
    var style = Date.FormatStyle(date: .complete, time: .omitted)
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return Text(day.formatted(style))
  }
}
