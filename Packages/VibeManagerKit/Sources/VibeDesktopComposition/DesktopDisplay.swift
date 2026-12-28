import Foundation
import Observation
import VibeApplication
import VibeDomain

/// How the user asked Windows or Linux to draw text (#500): more contrast, larger letters. The
/// window writes it as the system says it; what draws reads it under observation. On the Mac,
/// SwiftUI's environment says both.
@MainActor
@Observable
public final class DesktopDisplay {
  public static let shared = DesktopDisplay()

  /// Windows' contrast themes; GNOME's high contrast.
  public private(set) var increasedContrast = false
  /// 1 at the usual size; Windows and GNOME go past 2.
  public private(set) var textScale = 1.0

  public init() {}

  public func update(increasedContrast: Bool, textScale: Double) {
    if self.increasedContrast != increasedContrast { self.increasedContrast = increasedContrast }
    let scale = Self.usable(textScale)
    if self.textScale != scale { self.textScale = scale }
  }

  /// Whether the desktop asks for more contrast: the settings portal's `contrast`, or the theme
  /// GTK takes when GNOME's high contrast is on, for a portal that does not know the key.
  public nonisolated static func asksForContrast(portal: UInt32?, themeName: String?) -> Bool {
    portal == 1 || themeName?.hasPrefix("HighContrast") == true
  }

  /// Whether the windows are dark: the portal's `color-scheme` when it has a preference, otherwise
  /// what GTK was told, or the theme it draws with.
  public nonisolated static func isDark(
    portal: UInt32?, prefersDark: Bool, themeName: String?
  ) -> Bool {
    switch portal {
    case 1: true
    case 2: false
    default:
      (portal == nil && prefersDark) || themeName?.hasSuffix("Inverse") == true
        || themeName?.hasSuffix("-dark") == true
    }
  }

  /// GTK's `gtk-xft-dpi`, in 1024ths of a dot per inch, as a scale: 96 dpi is 1. Negative when
  /// the desktop says nothing.
  public nonisolated static func textScale(xftDPI: Int) -> Double {
    xftDPI > 0 ? usable(Double(xftDPI) / 1024 / 96) : 1
  }

  /// Never smaller than the interface was drawn for, nor so large that nothing fits.
  private nonisolated static func usable(_ scale: Double) -> Double {
    scale.isFinite ? min(max(scale, 1), 3) : 1
  }
}

/// The colours of the interface's words outside the Mac (#500), where SwiftCrossUI's own fall
/// under WCAG's 4.5:1 — its orange is at 2.3:1 on white. Each reads at 4.5:1 on every background
/// the windows have, at 7:1 in high contrast: `DesktopDisplayTests` checks them.
public enum DesktopPalette {
  public enum Role: CaseIterable, Sendable {
    /// What is said under or beside the rest.
    case secondary
    /// What waits for the user, or deserves care.
    case warning
    /// What failed.
    case error
    /// What is at work.
    case accent
    /// What is far from its limit (#920).
    case good
  }

  public static func color(_ role: Role, isDark: Bool, increasedContrast: Bool) -> ThemeColor {
    switch (role, increasedContrast) {
    case (.secondary, false): isDark ? "#C0BFBC" : "#5E5C64"
    case (.warning, false): isDark ? "#FFB266" : "#8F4100"
    case (.error, false): isDark ? "#FF9A9A" : "#B01019"
    case (.accent, false): isDark ? "#8CC2F5" : "#0B57A8"
    case (.good, false): isDark ? "#7FD39A" : "#1A6336"
    case (.secondary, true): isDark ? "#FFFFFF" : "#000000"
    case (.warning, true): isDark ? "#FFC98F" : "#6B2F00"
    case (.error, true): isDark ? "#FFC2C2" : "#8A0008"
    case (.accent, true): isDark ? "#B5D9FA" : "#003F85"
    case (.good, true): isDark ? "#B8F0C8" : "#0B4A22"
    }
  }

  /// The colour of a column of the sidebar (#881), the Mac's `SessionTaskStatus.tint` dark enough to
  /// be read as a word. Not orange: it says that an agent waits for the user.
  public static func tint(
    of status: SessionTaskStatus, isDark: Bool, increasedContrast: Bool
  ) -> ThemeColor {
    if increasedContrast { return isDark ? "#FFFFFF" : "#000000" }
    return switch status {
    case .todo, .archived: isDark ? "#A9B4C6" : "#4F5A6E"
    case .doing: isDark ? "#8CC2F5" : "#0B57A8"
    case .waiting: isDark ? "#D2ABF4" : "#7A3DB8"
    case .done: isDark ? "#7FD39A" : "#1A6336"
    }
  }

  /// The class of an icon in that colour.
  public static func tintClass(of status: SessionTaskStatus) -> String {
    "polyvibe-status-\(status.rawValue)"
  }

  /// GTK's rules: GNOME's look (`GnomeStyle`), then the labels the application makes itself — the
  /// default theme's dimmed labels and its warning colour do not reach 4.5:1 either.
  public static func styleSheet(isDark: Bool, increasedContrast: Bool) -> String {
    func hex(_ role: Role) -> String {
      color(role, isDark: isDark, increasedContrast: increasedContrast).hex
    }
    let words = """
      label.dim-label { color: \(hex(.secondary)); opacity: 1; }
      label.warning, label.polyvibe-warning { color: \(hex(.warning)); }
      label.error, label.polyvibe-critical { color: \(hex(.error)); }
      label.accent { color: \(hex(.accent)); }
      image.polyvibe-secondary { color: \(hex(.secondary)); }
      image.polyvibe-warning { color: \(hex(.warning)); }
      image.polyvibe-accent { color: \(hex(.accent)); }

      """
    let tints = SessionTaskStatus.allCases.map { status in
      let color = tint(of: status, isDark: isDark, increasedContrast: increasedContrast).hex
      return "image.\(tintClass(of: status)) { color: \(color); }\n"
    }.joined()
    // The theme's selection has a colour of its own in high contrast; the usual one is a shade of
    // grey on which every tone still reads.
    let selection = """
      row:selected label.dim-label, row:selected label.warning, row:selected label.error,
      row:selected label.accent, row:selected image { color: inherit; }

      """
    return GnomeStyle.sheet(isDark: isDark, increasedContrast: increasedContrast) + tints + words
      + (increasedContrast ? selection : "")
  }
}
