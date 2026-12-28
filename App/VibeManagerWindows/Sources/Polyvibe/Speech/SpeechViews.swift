#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition
  import VibePresentation

  /// What dictation and the voice say over the composer (#511): the Mac's popover and pill.
  struct SpeechNotices: View {
    @State var panel = SpeechScreen.shared.panel

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(panel.value?.notices ?? []) { notice in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(notice.title).font(.ui(.headline))
              if let detail = notice.detail { Text(detail).font(.ui(.caption)) }
              if let progress = notice.progress { ProgressView(value: progress) }
              if notice.id == "recording" { SpeechLevel() }
            }
            Spacer()
            ForEach(notice.buttons) { button in
              Button(button.title) {
                SpeechScreen.shared.presentation.perform(button.action)
                if button.action == .dictate { SpeechScreen.shared.field.focus() }
              }
            }
          }
        }
      }
    }
  }

  /// What the microphone hears, so that a silent one is seen while speaking.
  private struct SpeechLevel: View {
    @State var level = SpeechScreen.shared.level

    var body: some View {
      ProgressView(value: Double(level.value) / 10).frame(width: 160)
    }
  }

  /// The composer's microphone, and the audio mode where there is a voice.
  struct SpeechButtons: View {
    @State var panel = SpeechScreen.shared.panel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
      HStack(spacing: 4) {
        if let microphone = panel.value?.microphone {
          SymbolButton(
            microphone.title, symbol: microphone.isRecording ? .stop : .microphone, look: .subtle,
            showsTitle: false, isOn: microphone.isRecording
          ) {
            SpeechScreen.shared.toggleDictation()
          }
          .disabled(!microphone.isEnabled)
        }
        if let audioMode = panel.value?.audioMode {
          SymbolButton(
            String(localized: SpeechPresentation.audioModeTitle),
            symbol: audioMode ? .sound : .muted, look: .subtle, showsTitle: false, isOn: audioMode,
            spoken: SpokenState.selected(
              String(localized: SpeechPresentation.audioModeTitle), audioMode)
          ) {
            SpeechScreen.shared.presentation.toggleAudioMode()
          }
        }
      }
      // Reading an answer without a voice leads there too, from the conversation.
      .onAppear {
        SpeechScreen.shared.presentation.showSettings = {
          SettingsPresence.shared.open { openWindow(id: "settings") }
        }
      }
    }
  }
#endif
