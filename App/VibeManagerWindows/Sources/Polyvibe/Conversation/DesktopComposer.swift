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
      placeholder = ComposerInput.placeholder(of: model)
      name = ComposerWords.name(agent: model.agentName, placeholder: placeholder)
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

  struct DesktopComposer: View {
    let model: ConversationModel
    let snapshot: ComposerSnapshot
    let screen: ConversationScreen
    @Environment(\.chooseFile) private var chooseFile

    var body: some View {
      VStack(alignment: .leading) {
        SpeechNotices()
        ForEach(snapshot.suggestions) { match in
          Button(
            (snapshot.selectedCommand == match.id ? "› " : "") + match.command.invocation,
            spoken: SpokenState.selected(
              match.command.invocation, snapshot.selectedCommand == match.id)
          ) {
            model.insertCommand(match.command)
          }
        }
        // The text and its buttons in one card, as on the Mac.
        VStack(alignment: .leading, spacing: 4) {
          ForEach(snapshot.attachments, id: \.self) { file in
            Button(file.lastPathComponent + " ×", spoken: ComposerWords.remove(file)) {
              model.removeAttachment(file)
            }
          }
          field
          buttons
        }
        .padding(6)
        .card()
      }
      .padding(8)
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
        .frame(height: 72)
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
