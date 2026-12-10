import SwiftUI
import VibeApplication
import VibePresentation

extension EnvironmentValues {
  /// The application's reading aloud; `nil` where there is none — before macOS 15, or in a view
  /// out of a conversation.
  @Entry public var readAloud: ReadAloudController?
}

/// The voice reading an answer, above the conversation, with the way to stop it.
struct ReadingAloudPill: View {
  let readAloud: ReadAloudController
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance

  var body: some View {
    Button {
      readAloud.stop()
    } label: {
      HStack(spacing: 8) {
        if readAloud.isLoading {
          ProgressView().controlSize(.mini)
          Text("Preparing the voice…", bundle: .module)
        } else {
          Image(systemName: "speaker.wave.2.fill")
            .symbolEffect(.variableColor.iterative, options: .repeating)
          Text("Reading aloud", bundle: .module)
        }
        Image(systemName: "stop.fill").font(.system(size: 9))
      }
      .font(theme.interfaceFont(size: appearance.textSize.scaled(12.5), weight: .semibold))
      .foregroundStyle(theme.text.color)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(theme.raised.color, in: Capsule())
      .overlay(Capsule().stroke(theme.border.color))
      .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text("Stop Reading", bundle: .module))
    .instantTooltip(Text("Stop Reading", bundle: .module))
    .padding(.top, 10)
  }
}

/// A reading that failed, above the conversation: what to do about it, and the way to Settings.
struct ReadingFailedNotice: View {
  let readAloud: ReadAloudController
  @Environment(\.conversationTheme) private var theme
  @Environment(\.conversationAppearance) private var appearance
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(theme.secondaryText.color)
      VStack(alignment: .leading, spacing: 2) {
        Text("The answer could not be read aloud.", bundle: .module)
          .font(theme.interfaceFont(size: appearance.textSize.scaled(12.5), weight: .semibold))
        Text(
          "Try again. If it keeps failing, delete the model in Settings › Voice and download it again.",
          bundle: .module
        )
        .font(theme.interfaceFont(size: appearance.textSize.scaled(11.5)))
        .foregroundStyle(theme.secondaryText.color)
        .fixedSize(horizontal: false, vertical: true)
      }
      Button {
        readAloud.dismissProblem()
        readAloud.showSettings?()
        openSettings()
      } label: {
        Text("Settings", bundle: .module)
      }
      Button {
        readAloud.dismissProblem()
      } label: {
        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Dismiss", bundle: .module))
    }
    .foregroundStyle(theme.text.color)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .frame(maxWidth: 460)
    .background(theme.raised.color, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.border.color))
    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
    .padding(.top, 10)
  }
}

/// The audio mode (#357): each answer that arrives in the conversation on screen is read aloud.
/// A discussion reads them too: it shows on, and stays so until the discussion ends.
struct AudioModeButton: View {
  @Bindable var readAloud: ReadAloudController
  let conversation: ObjectIdentifier
  @Environment(\.conversationTheme) private var theme
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    let isDiscussing =
      readAloud.readsConversation == conversation && !readAloud.readsNextAnswerOnly
    let isOn = readAloud.settings.readsAnswers || isDiscussing
    Button {
      // A discussion reads its answers whatever the mode: nothing to turn off before it ends.
      guard !isDiscussing else { return }
      readAloud.settings.readsAnswers.toggle()
      // Without its model, Settings shows where it is downloaded.
      if readAloud.settings.readsAnswers, !readAloud.isModelInstalled {
        readAloud.showSettings?()
        openSettings()
      }
    } label: {
      Image(systemName: isOn ? "speaker.wave.2.fill" : "speaker.slash")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(isOn ? theme.onAccent.color : theme.text.color)
        .frame(width: 28, height: 28)
        .background(isOn ? theme.accent.color : theme.surface.color, in: Circle())
        .overlay(Circle().stroke(isOn ? Color.clear : theme.border.color))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text("Audio Mode", bundle: .module))
    .accessibilityValue(isOn ? Text("On", bundle: .module) : Text("Off", bundle: .module))
    .instantTooltip(
      isOn
        ? Text("Audio mode on: answers are read as they arrive", bundle: .module)
        : Text("Audio mode: read the answers as they arrive", bundle: .module))
  }
}
