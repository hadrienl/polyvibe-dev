#if os(Windows) || os(Linux)
  import SwiftCrossUI
  import VibeApplication
  import VibePresentation

  /// The themes of a menu, drawn small under it: a click chooses one, as in the Mac's grid. The menu
  /// stays what the keyboard and a screen reader use, and names the one chosen.
  struct ThemeStrip: View {
    private struct Line: Identifiable {
      let id: Int
      let options: [SettingsOption]
    }

    /// Four of these in the narrowest page there is.
    private static let columns = 4

    let selection: String
    let options: [SettingsOption]
    let isEnabled: Bool
    let choose: @MainActor (String) -> Void

    private var lines: [Line] {
      let drawn = options.filter { $0.theme != nil }
      return stride(from: 0, to: drawn.count, by: Self.columns).map { start in
        Line(id: start, options: Array(drawn[start..<min(start + Self.columns, drawn.count)]))
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(lines) { line in
          HStack(spacing: 8) {
            ForEach(line.options) { option in
              if let theme = option.theme {
                ThemeThumbnail(
                  theme: theme, name: option.title.string, isChosen: option.id == selection
                )
                .onTapGesture { if isEnabled { choose(option.id) } }
              }
            }
            Spacer(minLength: 0)
          }
        }
      }
      .padding(.top, 4)
    }
  }

  private struct ThemeThumbnail: View {
    private static let width = 92.0
    private static let height = 60.0
    private static let ring = 2

    let theme: ConversationTheme
    let name: String
    let isChosen: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        ZStack {
          RoundedRectangle(cornerRadius: 8).fill(isChosen ? .accentText : .clear)
          RoundedRectangle(cornerRadius: 6).fill(color(theme.border)).padding(Self.ring)
          RoundedRectangle(cornerRadius: 5).fill(color(theme.background)).padding(Self.ring + 1)
          conversation.padding(Self.ring + 8)
        }
        .frame(width: Self.width, height: Self.height)
        Text(name).font(.ui(.caption)).lineLimit(1).foregroundColor(.secondaryText)
          .padding(.horizontal, Self.ring)
          .frame(width: Self.width, alignment: .leading)
      }
    }

    /// A message of the user's, two lines of the agent's and a call: what the Mac's card shows.
    private var conversation: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 0) {
          Spacer(minLength: 0)
          bar(theme.bubble, width: 30, height: 8)
        }
        bar(theme.text, opacity: 0.7, width: 50, height: 4)
        bar(theme.text, opacity: 0.45, width: 36, height: 4)
        HStack(spacing: 4) {
          Circle().fill(color(theme.accent)).frame(width: 6, height: 6)
          bar(theme.border, width: 26, height: 4)
          Spacer(minLength: 0)
        }
      }
    }

    private func bar(
      _ tint: ThemeColor, opacity: Double = 1, width: Double, height: Double
    ) -> some View {
      RoundedRectangle(cornerRadius: height / 2)
        .fill(color(tint, opacity: opacity)).frame(width: width, height: height)
    }

    private func color(_ color: ThemeColor, opacity: Double = 1) -> Color {
      Color(
        red: color.red, green: color.green, blue: color.blue, opacity: color.opacity * opacity)
    }
  }
#endif
