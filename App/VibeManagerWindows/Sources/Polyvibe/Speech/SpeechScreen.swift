#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
  import VibeDomain
  import VibePresentation

  #if os(Windows)
    import WinSDK
  #endif

  /// The dictation and the voice in the window (#511): what `SpeechPresentation` says, kept where
  /// SwiftCrossUI's views observe it, and the composer's native field, where what was said goes.
  @MainActor
  final class SpeechScreen {
    static let shared = SpeechScreen()

    let presentation: SpeechPresentation
    let panel: ModelMirror<SpeechPanel?>
    /// How loud the microphone is, in tenths: drawn again only when it changes by one.
    let level: ModelMirror<Int>
    let field = SpeechField()
    private let hiding: ModelWatch<Bool>

    private init() {
      let model = Shell.shared.environment.appModel
      let presentation = SpeechPresentation(environment: Shell.shared.environment)
      self.presentation = presentation
      panel = ModelMirror { presentation.panel }
      level = ModelMirror {
        // About 0.3 is a voice close to the microphone.
        min(Int(((model.dictation?.level ?? 0) * 33).rounded(.up)), 10)
      }
      // The composer under a draft or Open Quickly, or replaced by the agent's terminal.
      hiding = ModelWatch({
        MainStage(model).isShown || model.quickOpen.isPresented
          || TerminalsSnapshot(model)?.agentTerminal != nil
      }) { isHidden in
        if isHidden { presentation.composerHidden() }
      }
      presentation.insert = { [field] text, conversation in
        // The last letters typed first: WinUI tells them after a moment, its lines ended its own way.
        Shell.shared.conversation.composer.hearTyped()
        guard Shell.shared.conversation.reader.model === conversation,
          PromptText.normalizingLineBreaks(field.shownText)
            == PromptText.normalizingLineBreaks(conversation.draft), field.insert(text)
        else { return SpeechPresentation.append(text, to: conversation) }
        // Now, rather than when the field says it changed: drawn in between, it would be given the
        // draft from before.
        conversation.draft = field.shownText
      }
      #if os(Windows)
        presentation.openMicrophoneSettings = Self.openMicrophoneSettings
      #endif
    }

    /// The microphone's button. The field takes the keyboard back: Escape there cancels.
    func toggleDictation() {
      presentation.toggleDictation()
      field.focus()
    }

    /// Another conversation on screen. Told on a later turn: it is said while the models are read,
    /// which this changes.
    static func show(_ conversation: ConversationModel?) {
      Task { @MainActor in
        guard Shell.shared.conversation.reader.model === conversation else { return }
        shared.field.forgetCaret()
        shared.presentation.show(conversation)
      }
    }

    #if os(Windows)
      private static func openMicrophoneSettings() {
        _ = "open".withCString(encodedAs: UTF16.self) { verb in
          "ms-settings:privacy-microphone".withCString(encodedAs: UTF16.self) { address in
            // Opens outside: the constant address of Windows' own page about the microphone.
            ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
          }
        }
      }
    #endif
  }
#endif
