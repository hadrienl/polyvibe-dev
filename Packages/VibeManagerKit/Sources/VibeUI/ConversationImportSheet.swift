import SwiftUI
import VibeApplication

/// The conversations of Claude Code and Codex that sessions can take up (#693), by folder, each
/// with its box, and a box for each folder and for them all.
struct ConversationImportSheet: View {
  @Bindable var model: ConversationImportModel
  let convert: () -> Void
  let dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 14)
      content
      Divider()
      footer
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
    .frame(width: 660, height: 680)
    .accessibilityIdentifier("conversation-import")
  }

  // MARK: - Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 6) {
        Group {
          if model.isFirstLaunch {
            Text(
              "Welcome to Polyvibe", bundle: .module,
              comment: "Title of the import of conversations, at a first launch.")
          } else {
            Text(
              "Import Conversations", bundle: .module,
              comment: "Title of the import of conversations, opened from the File menu.")
          }
        }
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
        Text(
          """
          You have conversations under way in Claude Code and Codex. Bring them into Polyvibe to \
          keep working on them as sessions, without starting over.
          """,
          bundle: .module,
          comment: "Under the title of the import of conversations: what it is for."
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 10) {
        point(
          "rectangle.stack.badge.plus",
          title: Text(
            "Each one becomes a session", bundle: .module,
            comment: "Import of conversations, first point: what a conversation becomes."),
          text: Text(
            """
            In its project's folder, in Waiting. Nothing runs until you write to it: its agent \
            then picks the conversation up where you left it, with all its context.
            """,
            bundle: .module,
            comment: "Import of conversations, first point: what a conversation becomes."))
        point(
          "checkmark.shield",
          title: Text(
            "Your originals stay untouched", bundle: .module,
            comment: "Import of conversations, second point: the originals are never changed."),
          text: Text(
            """
            Polyvibe goes on with a copy. Go back to Claude Code or Codex at any time and you \
            find each conversation exactly as you left it; what you say in Polyvibe stays here.
            """,
            bundle: .module,
            comment: "Import of conversations, second point: the originals are never changed."))
        point(
          "checklist",
          title: Text(
            "You choose", bundle: .module,
            comment: "Import of conversations, third point: what to bring is the user's choice."),
          text: Text(
            """
            Untick those you would rather leave behind. One still open in a terminal is left \
            unticked: close it there before bringing it here.
            """,
            bundle: .module,
            comment: "Import of conversations, third point: what to bring is the user's choice."))
      }
    }
  }

  private func point(_ symbol: String, title: Text, text: Text) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol)
        .foregroundStyle(.tint)
        .frame(width: 20)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        title.fontWeight(.semibold)
        text
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.callout)
    .accessibilityElement(children: .combine)
  }

  // MARK: - List

  @ViewBuilder
  private var content: some View {
    switch model.phase {
    case .scanning:
      VStack(spacing: 10) {
        ProgressView()
        Text(
          "Looking for your conversations…", bundle: .module,
          comment: "While the conversations of Claude Code and Codex are looked for."
        )
        .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .ready, .converting, .failed:
      if model.conversations.isEmpty {
        Text(
          "No conversation of the last 14 days was found in Claude Code or Codex.",
          bundle: .module, comment: "Import of conversations, when none was found."
        )
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        list
      }
    }
  }

  private var list: some View {
    VStack(spacing: 0) {
      Divider()
      HStack(spacing: 10) {
        Toggle(sources: boxes(model.conversations), isOn: \.isOn) {
          Text("Select All", bundle: .module, comment: "Ticks every conversation to import.")
            .fontWeight(.semibold)
        }
        .toggleStyle(.checkbox)
        Text(
          "\(model.selectedCount) of \(model.conversations.count)", bundle: .module,
          comment: "How many conversations are ticked, out of how many were found."
        )
        .foregroundStyle(.secondary)
        .monospacedDigit()
        Spacer()
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 8)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(model.folders) { folder in
            folderSection(folder)
          }
        }
        .padding(.bottom, 8)
      }
      .disabled(model.phase == .converting)
    }
  }

  private func folderSection(_ folder: ConversationImportModel.Folder) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Toggle(sources: boxes(folder.conversations), isOn: \.isOn) {
          HStack(spacing: 6) {
            Image(systemName: "folder")
              .foregroundStyle(.secondary)
              .accessibilityHidden(true)
            Text(verbatim: folder.name)
              .fontWeight(.semibold)
            Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(
          Text(
            "All of \(folder.name)", bundle: .module,
            comment: "VoiceOver, the box ticking every conversation of a folder: its name."))
      }
      .padding(.horizontal, 20)
      .padding(.top, 12)
      .padding(.bottom, 4)
      ForEach(folder.conversations) { conversation in
        row(conversation)
      }
    }
  }

  private func row(_ conversation: ImportableConversation) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Toggle(isOn: binding(conversation)) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(verbatim: model.agentName(conversation.providerID))
              .font(.caption.weight(.semibold))
              .padding(.horizontal, 6)
              .padding(.vertical, 1)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(verbatim: conversation.title)
              .fontWeight(.medium)
              .lineLimit(1)
          }
          if let message = conversation.lastMessage {
            lastMessage(message, agent: model.agentName(conversation.providerID))
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          if conversation.isOpenElsewhere {
            Label {
              Text(
                "Still open in a terminal: close it there before picking it up here.",
                bundle: .module,
                comment: "Under a conversation to import that an agent still runs in a terminal.")
            } icon: {
              Image(systemName: "terminal")
            }
            .font(.caption)
            .foregroundStyle(.orange)
          }
        }
      }
      .toggleStyle(.checkbox)
      Spacer(minLength: 8)
      Text(conversation.lastActivity, format: .relative(presentation: .named))
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.leading, 44)
    .padding(.trailing, 20)
    .padding(.vertical, 6)
    .accessibilityElement(children: .combine)
  }

  private func lastMessage(_ message: ImportableConversationMessage, agent: String) -> Text {
    switch message.author {
    case .user:
      Text(
        "You: \(message.text)", bundle: .module,
        comment: "The last message of a conversation to import, written by the user.")
    case .agent:
      Text(
        "\(agent): \(message.text)", bundle: .module,
        comment: "The last message of a conversation to import, the agent's: its name, then it.")
    }
  }

  // MARK: - Footer

  private var footer: some View {
    HStack(spacing: 12) {
      if case .failed(let message) = model.phase {
        Text(verbatim: message)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(
          "Find this screen again in File › Import Conversations….", bundle: .module,
          comment: "Footer of the screen importing conversations: where to find it later."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      Spacer()
      Button(action: dismiss) {
        if model.isFirstLaunch {
          Text(
            "Skip", bundle: .module, comment: "Closes the import of conversations, importing none.")
        } else {
          Text(
            "Cancel", bundle: .module,
            comment: "Closes the import of conversations, importing none.")
        }
      }
      .keyboardShortcut(.cancelAction)
      .disabled(model.phase == .converting)
      Button(action: convert) {
        if model.selectedCount == 0 {
          Text(
            "Import", bundle: .module, comment: "Imports the conversations ticked, when none is.")
        } else {
          Text(
            "Import \(model.selectedCount) Sessions", bundle: .module,
            comment: "Imports the conversations ticked, each as a session: how many.")
        }
      }
      .keyboardShortcut(.defaultAction)
      .disabled(model.selectedCount == 0 || model.phase == .converting || model.phase == .scanning)
    }
  }

  // MARK: - Bindings

  private func binding(_ conversation: ImportableConversation) -> Binding<Bool> {
    Binding(
      get: { model.isSelected(conversation) },
      set: { if $0 != model.isSelected(conversation) { model.toggle(conversation) } })
  }

  /// The boxes of several conversations: a box over them, `Toggle(sources:)`, is drawn mixed
  /// when some are ticked, and ticks or unticks them all.
  private func boxes(_ conversations: [ImportableConversation]) -> [Box] {
    conversations.map { Box(isOn: binding($0)) }
  }

  private struct Box {
    let isOn: Binding<Bool>
  }
}
