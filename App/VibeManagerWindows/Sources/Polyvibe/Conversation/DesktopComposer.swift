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

  /// What is around the composer's text. Not the text: each key would lay the window out (#890).
  struct ComposerSnapshot: Equatable {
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
    let screen: ConversationScreen
    /// Observed here, and not by what shows the session: a first letter, which lets the message be
    /// sent, draws the composer again and nothing else.
    @State var snapshot: ModelMirror<ComposerSnapshot?>
    @Environment(\.chooseFile) private var chooseFile

    init(
      model: ConversationModel, snapshot: ModelMirror<ComposerSnapshot?>, screen: ConversationScreen
    ) {
      self.model = model
      self.screen = screen
      _snapshot = State(wrappedValue: snapshot)
    }

    var body: some View {
      if let snapshot = snapshot.value { composer(snapshot) }
    }

    private func composer(_ snapshot: ComposerSnapshot) -> some View {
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
          field(snapshot)
          buttons(snapshot)
        }
        .padding(6)
        .card()
      }
      .padding(8)
    }

    private func field(_ snapshot: ComposerSnapshot) -> some View {
      SwiftCrossUI.TextEditor(text: screen.draft(of: model))
        // One inspection for both: a second one is handed the first one's container, not the
        // field.
        .inspect([.onCreate, .afterUpdate]) {
          if ComposerInput.connectOnce($0, screen: screen) {
            screen.composerFocus.connect($0)
            SpeechScreen.shared.field.connect($0)
          } else {
            // Another session's, in the field that stays. Not as the field is made: the draft read
            // there would be observed. It is drawn just after.
            screen.showDraft()
          }
          ComposerInput.show(
            $0, placeholder: snapshot.placeholder, isEditable: snapshot.editable)
          NativeAccessibility.setLabel(snapshot.name, of: $0)
        }
        .frame(height: 72)
        .disabled(!snapshot.editable)
    }

    private func buttons(_ snapshot: ComposerSnapshot) -> some View {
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
