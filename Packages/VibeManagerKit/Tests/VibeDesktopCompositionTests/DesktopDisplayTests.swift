import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition

/// Contrast and enlarged text on Windows and Linux (#500).
@MainActor
@Suite("Contrast and text size outside the Mac")
struct DesktopDisplayTests {
  /// What the words are drawn on: WinUI's window, layer and card, GTK's window, view and header
  /// bar, light then dark.
  private static let backgrounds: [Bool: [ThemeColor]] = [
    false: ["#FFFFFF", "#F6F5F4", "#FAFAFA", "#F3F3F3", "#E6E5E4"],
    true: ["#000000", "#202020", "#353535", "#2D2D2D", "#3D3D3D"],
  ]

  @Test("Every colour of a word is legible on every background, and more so in high contrast")
  func legible() {
    for (isDark, others) in Self.backgrounds {
      let surfaces = DesktopSurface.System.allCases.flatMap { system in
        DesktopSurface.allCases.map {
          $0.color(on: system, isDark: isDark, increasedContrast: false)
        }
      }
      let backgrounds = others + surfaces
      for role in DesktopPalette.Role.allCases {
        for background in backgrounds {
          for (increased, needed) in [(false, 4.5), (true, 7.0)] {
            let color = DesktopPalette.color(
              role, isDark: isDark, increasedContrast: increased)
            let contrast = color.contrast(with: background)
            #expect(
              contrast >= needed, "\(role) \(color.hex) on \(background.hex): \(contrast)")
          }
        }
      }
    }
  }

  @Test("Every colour of a column is legible on every surface")
  func tints() {
    for isDark in [false, true] {
      for increased in [false, true] {
        for status in SessionTaskStatus.allCases {
          let color = DesktopPalette.tint(
            of: status, isDark: isDark, increasedContrast: increased)
          for system in DesktopSurface.System.allCases {
            for surface in DesktopSurface.allCases {
              let behind = surface.color(
                on: system, isDark: isDark, increasedContrast: increased)
              #expect(
                color.contrast(with: behind) >= 4.5, "\(status) \(color.hex) on \(behind.hex)")
            }
          }
        }
      }
    }
  }

  @Test("High contrast is read from the portal, or from GTK's theme when it does not know it")
  func contrast() {
    #expect(DesktopDisplay.asksForContrast(portal: 1, themeName: nil))
    #expect(DesktopDisplay.asksForContrast(portal: nil, themeName: "HighContrast"))
    #expect(DesktopDisplay.asksForContrast(portal: 0, themeName: "HighContrastInverse"))
    #expect(!DesktopDisplay.asksForContrast(portal: 0, themeName: "Adwaita"))
    #expect(!DesktopDisplay.asksForContrast(portal: nil, themeName: nil))
  }

  @Test("The windows are dark as the portal says, or as GTK is without it")
  func dark() {
    let isDark = DesktopDisplay.isDark
    #expect(isDark(1, false, "Adwaita"))
    #expect(!isDark(2, true, "HighContrastInverse"))
    #expect(!isDark(0, true, "Adwaita"))
    #expect(isDark(0, false, "HighContrastInverse"))
    #expect(isDark(nil, true, nil))
    #expect(!isDark(nil, false, "HighContrast"))
  }

  @Test("The text's scale is the system's, within what the windows can hold")
  func scale() {
    #expect(DesktopDisplay.textScale(xftDPI: 96 * 1024) == 1)
    #expect(DesktopDisplay.textScale(xftDPI: 144 * 1024) == 1.5)
    #expect(DesktopDisplay.textScale(xftDPI: -1) == 1)
    #expect(DesktopDisplay.textScale(xftDPI: 48 * 1024) == 1)
    #expect(DesktopDisplay.textScale(xftDPI: 960 * 1024) == 3)
    let display = DesktopDisplay()
    display.update(increasedContrast: true, textScale: .nan)
    #expect(display.increasedContrast)
    #expect(display.textScale == 1)
  }
}
