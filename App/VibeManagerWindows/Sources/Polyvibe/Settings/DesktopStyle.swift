#if os(Linux) || os(Windows)
  import SwiftCrossUI
  import VibeApplication
  import VibeDesktopComposition

  /// Apply the portal value to both windows; Windows keeps WinUIBackend's UISettings observer.
  struct DesktopAppearanceRoot<Content: View>: View {
    struct Display: Equatable {
      var increasedContrast: Bool
      var textScale: Double
    }

    let content: Content
    /// Observed here so that every view under it is drawn again in the colours and the sizes the
    /// system asks for.
    @State private var display: ModelMirror<Display>
    #if os(Linux)
      @State private var appearance = DesktopAppearance.shared
    #endif

    init(@ViewBuilder content: () -> Content) {
      self.content = content()
      _ = DesktopAppearance.shared
      _display = State(
        wrappedValue: ModelMirror {
          Display(
            increasedContrast: DesktopDisplay.shared.increasedContrast,
            textScale: DesktopDisplay.shared.textScale)
        })
    }

    var body: some View {
      let _ = display.value
      #if os(Linux)
        content.font(.ui(.body)).environment(\.colorScheme, appearance.scheme)
      #else
        content.font(.ui(.body))
      #endif
    }
  }

  extension Font {
    /// A text's role at the size the system asks for. WinUI enlarges its text by itself;
    /// GtkBackend writes pixels, which GNOME's larger text does not change.
    @MainActor
    static func ui(_ role: TextRole) -> Font {
      #if os(Linux)
        role.font.scaled(by: DesktopDisplay.shared.textScale)
      #else
        role.font
      #endif
    }
  }

  extension Color {
    /// The interface's own words, legible on every background of the windows, in both schemes and
    /// in high contrast: SwiftCrossUI's gray, orange and red are not (`DesktopPalette`).
    @MainActor static var secondaryText: Color { palette(.secondary) }
    @MainActor static var warningText: Color { palette(.warning) }
    @MainActor static var errorText: Color { palette(.error) }
    @MainActor static var accentText: Color { palette(.accent) }

    @MainActor
    private static func palette(_ role: DesktopPalette.Role) -> Color {
      func color(_ isDark: Bool) -> Color {
        let color = DesktopPalette.color(
          role, isDark: isDark, increasedContrast: DesktopDisplay.shared.increasedContrast)
        return Color(red: color.red, green: color.green, blue: color.blue)
      }
      return .adaptive(light: color(false), dark: color(true))
    }
  }
#endif
