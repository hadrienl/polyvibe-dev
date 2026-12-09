import CompanionCore
import SwiftUI

/// The composer's microphone (#701): a tap starts a dictation, what is said written in the draft
/// at the cursor as it is recognized; a second tap stops it. Nothing is sent: the user reads the
/// text over and sends it, as with the Mac's dictation (#340).
struct DictationButton: View {
  @Binding var draft: String
  @Binding var selection: TextSelection?
  @State private var dictation = DictationController()
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    button
      .buttonBorderShape(.circle)
      .accessibilityLabel(label)
      .accessibilityValue(downloadValue)
      .accessibilityHint(hint)
      .onChange(of: draft) { _, draft in dictation.draftChanged(draft) }
      // The microphone is never left open behind the user: what was recognized stays.
      .onChange(of: scenePhase) { _, phase in if phase == .background { dictation.release() } }
      .onDisappear { dictation.release() }
      // Disabled as the message goes: what is heard after is not written in what was sent, which
      // the composer would then keep for an edit of the user's.
      .onChange(of: isEnabled) { _, enabled in if !enabled { dictation.release() } }
      .alert(
        title, isPresented: problemShown, presenting: dictation.problem,
        actions: actions, message: message)
  }

  @ViewBuilder
  private var button: some View {
    let button = Button(action: toggle) {
      Group {
        switch dictation.phase {
        case .idle: Image(systemName: "mic")
        case .listening: Image(systemName: "stop.fill")
        case .preparing:
          // The language's model being downloaded shows how far it is.
          if let download = dictation.download {
            ProgressView(value: download).progressViewStyle(.circular)
          } else {
            ProgressView()
          }
        case .finishing: ProgressView()
        }
      }
      .font(.body.weight(.semibold))
      .frame(width: 30, height: 30)
    }
    if dictation.phase == .listening {
      button.buttonStyle(.glassProminent).tint(.red)
        .background { voice }
    } else {
      button.buttonStyle(.glass)
    }
  }

  /// A halo that swells with the voice the microphone hears, from the moment it opens: the words
  /// take a moment to be recognized, the listening shows at once. Without motion, it only brightens.
  private var voice: some View {
    let level = CGFloat(dictation.level)
    return Circle()
      .fill(.red.opacity(0.18 + 0.32 * level))
      // Within the composer's spacing, over neither the field nor the send button.
      .scaleEffect(reduceMotion ? 1.2 : 1.05 + 0.3 * level)
      .animation(.easeOut(duration: 0.12), value: dictation.level)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var label: Text {
    switch dictation.phase {
    case .idle: Text("Dictate")
    case .preparing: Text("Preparing the speech model…")
    case .listening, .finishing: Text("Stop Dictation")
    }
  }

  /// How far the language's model is downloaded, for VoiceOver.
  private var downloadValue: Text {
    guard let download = dictation.download else { return Text(verbatim: "") }
    return Text(verbatim: download.formatted(.percent.precision(.fractionLength(0))))
  }

  private var hint: Text {
    switch dictation.phase {
    case .idle, .listening: Text(verbatim: "")
    case .preparing: Text("Cancels the dictation.")
    case .finishing: Text("Stops now, keeping what was transcribed.")
    }
  }

  private func toggle() {
    dictation.toggle(draft: draft, cursor: cursor, read: { draft }) { edit in
      draft = edit.draft
      let index = edit.draft.utf16.index(edit.draft.startIndex, offsetBy: edit.cursor)
      selection = TextSelection(insertionPoint: index)
    }
  }

  /// The end of the selection, where the text goes: what is selected is kept.
  private var cursor: Int? {
    guard let selection else { return nil }
    let end: String.Index? =
      switch selection.indices {
      case .selection(let range): range.upperBound
      case .multiSelection(let ranges): ranges.ranges.last?.upperBound
      @unknown default: nil
      }
    guard let end, end <= draft.endIndex else { return nil }
    return draft.utf16.distance(from: draft.startIndex, to: end)
  }

  private var problemShown: Binding<Bool> {
    Binding(
      get: { dictation.problem != nil },
      set: { if !$0 { dictation.dismissProblem() } })
  }

  private var title: Text {
    switch dictation.problem {
    case .microphoneDenied: Text("Polyvibe Companion may not use the microphone.")
    case .deviceUnsupported: Text("Dictation isn’t available on this device.")
    case .languageNotReserved: Text("The speech model of your language couldn’t be reserved.")
    case .unsupportedLanguage: Text("Dictation isn’t available in your language.")
    case .modelUnavailable: Text("The speech model could not be downloaded.")
    case .microphoneUnavailable: Text("The microphone can’t be used right now.")
    case .failed, nil: Text("What you said could not be transcribed.")
    }
  }

  @ViewBuilder
  private func actions(_ problem: CompanionDictation.Problem) -> some View {
    if problem == .microphoneDenied {
      Button("Open Settings") {
        // The application's own page of Settings, where its microphone is allowed.
        // Opens outside: iOS's own Settings address, built by UIKit, never one read from elsewhere.
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      }
      Button("Cancel", role: .cancel) {}
    } else {
      Button("OK", role: .cancel) {}
    }
  }

  private func message(_ problem: CompanionDictation.Problem) -> Text {
    switch problem {
    case .microphoneDenied:
      Text("Allow it in Settings › Polyvibe Companion › Microphone, then dictate again.")
    case .deviceUnsupported:
      Text("iOS’s speech recognition needs a more recent iPhone or iPad.")
    case .unsupportedLanguage:
      Text("iOS can’t transcribe any of your languages on this device yet.")
    case .languageNotReserved:
      Text("iOS allows each app only a few dictation languages. Try again later.")
    case .modelUnavailable:
      Text("Check the connection, then dictate again.")
    case .microphoneUnavailable:
      Text(
        "A call, another app or a disconnected headset may have taken it. Try again in a moment.")
    case .failed:
      Text("Dictate again: what was already transcribed stays in the message.")
    }
  }
}
