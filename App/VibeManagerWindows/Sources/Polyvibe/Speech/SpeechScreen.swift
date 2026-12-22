#if os(Linux) || os(Windows)
  import Foundation
  import VibeApplication
  import VibeDesktopComposition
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

    private init() {
      let model = Shell.shared.environment.appModel
      let presentation = SpeechPresentation(model: model)
      self.presentation = presentation
      panel = ModelMirror { presentation.panel }
      level = ModelMirror {
        // About 0.3 is a voice close to the microphone.
        min(Int(((model.dictation?.level ?? 0) * 33).rounded(.up)), 10)
      }
      presentation.insert = { [field] text, conversation in
        guard Shell.shared.conversation.reader.model === conversation, field.insert(text) else {
          return SpeechPresentation.append(text, to: conversation)
        }
      }
      #if os(Windows)
        presentation.openMicrophoneSettings = Self.openMicrophoneSettings
      #endif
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
