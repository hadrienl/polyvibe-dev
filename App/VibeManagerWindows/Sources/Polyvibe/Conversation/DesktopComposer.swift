#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibePresentation

  #if os(Windows)
    import WinUIBackend
  #else
    import GtkBackend
  #endif

  struct ComposerSnapshot: Equatable {
    let draft: String
    let attachments: [URL]
    let suggestions: [AgentCommandMatch]
    let selectedCommand: String?
    let editable: Bool
    /// What a screen reader calls the field: the agent it writes to, as on the Mac.
    let name: String
    let placeholder: String
    let canSend: Bool
    let working: Bool
    let effort: SessionEffortMenu?
    let canChangeEffort: Bool

    @MainActor init(_ model: ConversationModel, app: AppModel) {
      draft = model.draft
      attachments = model.attachments
      suggestions = model.showsCommandSuggestions ? model.commandSuggestions ?? [] : []
      selectedCommand =
        suggestions.indices.contains(model.selectedCommandIndex)
        ? suggestions[model.selectedCommandIndex].id : nil
      editable = model.acceptsInput
      // Before the agent has a conversation of its own, the session's.
      let provider = app.sessions.first { $0.id == model.sessionID }?.agent?.providerID
      let agent =
        model.agentName.isEmpty
        ? provider.map { app.agentNames[$0] ?? $0 } ?? "" : model.agentName
      placeholder = ComposerInput.placeholder(of: model, agent: agent)
      name = ComposerWords.name(agent: agent, placeholder: placeholder)
      canSend = model.canSend
      working = model.isAgentWorking
      effort = app.effortMenu(for: model.sessionID)
      canChangeEffort = app.canChangeEffort(of: model.sessionID)
    }
  }

  enum ComposerWords {
    /// What a screen reader calls the text of the session's conversation.
    static var conversation: String {
      String(localized: "Conversation", bundle: .target("VibeUI"))
    }

    static func name(agent: String, placeholder: String) -> String {
      agent.isEmpty
        ? placeholder
        : String(localized: "Message to \(agent)", bundle: .target("VibeConversationUI"))
    }

    static func remove(_ file: URL) -> String {
      String(
        localized: "Remove \(file.lastPathComponent)", bundle: .target("VibeConversationUI"))
    }
  }

  /// The commands that match what is typed, over the field they go in.
  struct CommandSuggestions: View {
    let matches: [AgentCommandMatch]
    let selected: String?
    let insert: @MainActor (AgentCommandMatch) -> Void

    var body: some View {
      if !matches.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(matches) { match in
            ChoiceRow(
              title: match.command.invocation, detail: "", symbol: .terminal,
              isSelected: selected == match.id
            ) {
              insert(match)
            }
          }
        }
        .padding(4)
        .card()
      }
    }
  }

  /// The files that go with a message, each taken away by its own button.
  struct AttachedFiles: View {
    let files: [URL]
    let remove: @MainActor (URL) -> Void

    var body: some View {
      ForEach(files, id: \.self) { file in
        HStack(spacing: 6) {
          SymbolView(.document, size: 14, tone: .secondary)
          Text(file.lastPathComponent).font(.ui(.caption)).lineLimit(1)
          SymbolButton(
            ComposerWords.remove(file), symbol: .dismiss, look: .subtle, showsTitle: false
          ) {
            remove(file)
          }
          Spacer()
        }
        .padding(.leading, 6)
      }
    }
  }

  struct DesktopComposer: View {
    let model: ConversationModel
    let snapshot: ComposerSnapshot
    let screen: ConversationScreen
    /// The conversation's: the composer is as wide as its column, on its background.
    let themes: DesktopConversationThemes
    @Environment(\.chooseFile) private var chooseFile

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        SpeechNotices()
        CommandSuggestions(matches: snapshot.suggestions, selected: snapshot.selectedCommand) {
          model.insertCommand($0.command)
        }
        // The text and its buttons in one card, as on the Mac.
        VStack(alignment: .leading, spacing: 4) {
          AttachedFiles(files: snapshot.attachments) { model.removeAttachment($0) }
          field
          buttons
        }
        .padding(6)
        .card()
      }
      .frame(maxWidth: themes.light.layout.contentWidth)
      .padding(.horizontal, 24)
      .padding(.top, 4)
      .padding(.bottom, 12)
      .frame(maxWidth: .infinity)
      .background(
        Color.adaptive(
          light: Self.color(themes.light.background), dark: Self.color(themes.dark.background)))
    }

    private static func color(_ color: ThemeColor) -> Color {
      Color(red: color.red, green: color.green, blue: color.blue)
    }

    private var field: some View {
      SwiftCrossUI.TextEditor(text: screen.draft(of: model))
        // One inspection for both: a second one is handed the first one's container, not the
        // field.
        .inspect([.onCreate, .afterUpdate]) {
          if ComposerInput.connectOnce($0, screen: screen) {
            screen.composerFocus.connect($0)
            SpeechScreen.shared.field.connect($0)
          }
          ComposerInput.show(
            $0, placeholder: snapshot.placeholder, isEditable: snapshot.editable)
          NativeAccessibility.setLabel(snapshot.name, of: $0)
        }
        .frame(height: 60)
        .disabled(!snapshot.editable)
    }

    private var buttons: some View {
      HStack(spacing: 4) {
        let attach = String(localized: "Attach Files…", bundle: .target("VibeUI"))
        SymbolButton(attach, symbol: .attach, look: .subtle, showsTitle: false) {
          Task { @MainActor in
            if let file = await chooseFile(title: attach, defaultButtonLabel: attach) {
              model.attach([file])
            }
          }
        }
        .disabled(!snapshot.editable)
        SpeechButtons()
        if let effort = snapshot.effort {
          let title = String(localized: "Reasoning effort", bundle: .target("VibeUI"))
          Text(title).font(.ui(.caption)).foregroundColor(.secondaryText)
          let levels = (effort.offersDefault ? [""] : []) + effort.levels
          Picker(
            of: levels.map(Self.levelName),
            selection: Binding(
              get: { Self.levelName(effort.current ?? "") },
              set: { name in
                guard let level = levels.first(where: { Self.levelName($0) == name }) else {
                  return
                }
                Shell.shared.environment.appModel.setEffort(
                  level.isEmpty ? nil : level, for: model.sessionID)
              })
          )
          .spoken(title)
          .disabled(!snapshot.canChangeEffort)
        }
        Spacer()
        if snapshot.working {
          SymbolButton(
            String(localized: "Interrupt", bundle: .target("VibeConversationUI")), symbol: .stop
          ) {
            Task { await model.interrupt() }
          }
        }
        SymbolButton(
          String(localized: "Send", bundle: .target("VibeUI")), symbol: .send, look: .accent,
          showsTitle: false
        ) {
          Task { await model.send() }
        }
        .disabled(!snapshot.canSend)
      }
    }

    private static func levelName(_ level: String) -> String {
      switch level {
      case "": String(localized: "Default", bundle: .target("VibeUI"))
      case "low": String(localized: "Low", bundle: .target("VibeUI"))
      case "minimal": String(localized: "Minimal", bundle: .target("VibeUI"))
      case "medium": String(localized: "Medium", bundle: .target("VibeUI"))
      case "high": String(localized: "High", bundle: .target("VibeUI"))
      case "xhigh": String(localized: "Extra High", bundle: .target("VibeUI"))
      case "max": String(localized: "Maximum", bundle: .target("VibeUI"))
      case "ultra": String(localized: "Ultra", bundle: .target("VibeUI"))
      default: level
      }
    }
  }
#endif
