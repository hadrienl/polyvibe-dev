import VibeApplication

/// What the windows of Windows and Linux are made of (#881): the colours of WinUI's solid
/// backgrounds and of libadwaita's, which neither SwiftCrossUI nor GTK alone gives.
/// `DesktopDisplayTests` checks that every colour of `DesktopPalette` reads on each of them.
public enum DesktopSurface: CaseIterable, Sendable {
  public enum System: CaseIterable, Sendable {
    /// Windows 11: `SolidBackgroundFillColorBase`, the layer and the card laid over it, their
    /// translucent fills resolved.
    case windows
    /// GNOME: libadwaita's `window`, `sidebar` and `card` colours.
    case gnome
  }

  /// Behind everything, the title bar included.
  case window
  /// Behind the list of a split window.
  case sidebar
  /// Behind what the list opens.
  case content
  /// A group of settings, a notice.
  case card

  public func color(on system: System, isDark: Bool, increasedContrast: Bool) -> ThemeColor {
    if increasedContrast { return isDark ? "#000000" : "#FFFFFF" }
    return switch (system, self) {
    case (.windows, .window), (.windows, .sidebar): isDark ? "#202020" : "#F3F3F3"
    case (.windows, .content): isDark ? "#272727" : "#F9F9F9"
    case (.windows, .card): isDark ? "#323232" : "#FFFFFF"
    case (.gnome, .window), (.gnome, .content): isDark ? "#222226" : "#FAFAFB"
    case (.gnome, .sidebar): isDark ? "#2E2E32" : "#EBEBED"
    case (.gnome, .card): isDark ? "#343437" : "#FFFFFF"
    }
  }

  /// The hairline around a card and between two surfaces.
  public static func stroke(
    on system: System, isDark: Bool, increasedContrast: Bool
  ) -> ThemeColor {
    if increasedContrast { return isDark ? "#FFFFFF" : "#000000" }
    return switch system {
    case .windows: isDark ? "#1D1D1D" : "#E5E5E5"
    case .gnome: isDark ? "#1C1C1F" : "#E0E0E2"
    }
  }
}

/// GNOME's look for a GTK 4 application (#881). GTK's own theme is the one of 2020; what GNOME's
/// applications look like now is libadwaita's sheet, which this one follows for the controls the
/// windows use. libadwaita itself is not asked for: Polyvibe needs GTK alone, on every desktop.
///
/// Hexadecimal colours, and no `var()`: GTK 4.14, which Ubuntu 24.04 has, does not know them.
enum GnomeStyle {
  static func sheet(isDark: Bool, increasedContrast: Bool) -> String {
    func hex(_ surface: DesktopSurface) -> String {
      surface.color(on: .gnome, isDark: isDark, increasedContrast: increasedContrast).hex
    }
    let stroke = DesktopSurface.stroke(
      on: .gnome, isDark: isDark, increasedContrast: increasedContrast
    ).hex
    let text = isDark ? "#FFFFFF" : (increasedContrast ? "#000000" : "#323237")
    let dot = DesktopPalette.color(
      .error, isDark: isDark, increasedContrast: increasedContrast
    ).hex
    // Surfaces and measures, in high contrast too: only the controls are left to its theme.
    let surfaces = """
      window.background { background-color: \(hex(.window)); color: \(text); }
      window.csd:not(.maximized):not(.fullscreen):not(.tiled):not(.tiled-left):not(.tiled-right) {
        border-radius: 12px;
      }
      window.csd:not(.maximized):not(.fullscreen):not(.tiled):not(.tiled-left):not(.tiled-right)
        > .polyvibe-root { border-radius: 0 0 12px 12px; }
      .polyvibe-window { background-color: \(hex(.window)); }
      .polyvibe-content { background-color: \(hex(.content)); }
      .polyvibe-sidebar { background-color: \(hex(.sidebar)); }
      .polyvibe-stroke { background-color: \(stroke); }
      .polyvibe-card {
        background-color: \(hex(.card)); border: 1px solid \(stroke); border-radius: 12px;
      }
      .polyvibe-dot {
        background-color: \(dot); border-radius: 3px; min-width: 6px; min-height: 6px;
      }
      .polyvibe-palette {
        background-color: \(hex(.card)); border: 1px solid \(stroke); border-radius: 15px;
        box-shadow: 0 6px 24px rgba(0, 0, 0, \(isDark ? "0.5" : "0.2"));
      }
      button.polyvibe-found { padding: 6px 8px; font-weight: normal; }
      button.polyvibe-found.polyvibe-chosen {
        background: alpha(currentColor, 0.1);
        \(increasedContrast ? "outline: 2px solid currentColor; outline-offset: -2px;" : "")
      }
      image.polyvibe-symbol { color: \(text); }
      image.polyvibe-on-accent { color: #FFFFFF; }
      label.polyvibe-badge, image.polyvibe-badge {
        min-width: 32px; min-height: 32px; border-radius: 8px;
        color: #FFFFFF; font-weight: bold;
      }
      label.polyvibe-monogram { color: #FFFFFF; font-weight: bold; }
      textview.polyvibe-composer {
        border: 1px solid \(stroke); border-radius: 9px; padding: 2px;
      }
      textview.polyvibe-composer:focus-within { border-color: alpha(currentColor, 0.7); }
      textview.polyvibe-composer.polyvibe-closed { border-style: solid; }
      textview.polyvibe-frameless { border-color: transparent; background: none; }
      textview.polyvibe-frameless > text { background: none; }
      textview.polyvibe-frameless:focus-within {
        border-color: \(increasedContrast ? "currentColor" : "transparent");
      }
      button.polyvibe-tool, button.polyvibe-row-tool { padding: 0; min-width: 0; }
      button.polyvibe-tool { min-height: 34px; }
      button.polyvibe-row-tool { min-height: 26px; }
      .polyvibe-tab button { min-width: 72px; min-height: 22px; padding: 4px 10px; }
      separator.polyvibe-grip { background: none; min-width: 6px; }
      separator.polyvibe-grip:focus-visible { background: alpha(currentColor, 0.5); }
      .polyvibe-code {
        background-color: alpha(currentColor, 0.07); border-radius: 6px; padding: 8px 10px;
      }
      button.polyvibe-icon { padding: 0; min-width: 30px; min-height: 30px; }
      button.polyvibe-option { padding: 6px 8px; font-weight: normal; }
      button.polyvibe-leading { margin-left: -16px; }
      separator.polyvibe-edge {
        background: none; min-width: 6px; box-shadow: inset -1px 0 0 0 \(stroke);
      }
      .polyvibe-field {
        background-color: \(hex(.card)); border: 1px solid \(stroke); border-radius: 9px;
      }
      .polyvibe-field textview, .polyvibe-field textview > text { background: none; }
      label.polyvibe-small, label.caption { font-size: 82%; }
      listview.navigation-sidebar, list.navigation-sidebar {
        background: none; padding: 0; color: \(text);
      }
      list.navigation-sidebar { padding: 0 6px 6px 6px; }
      listview.navigation-sidebar > row, list.navigation-sidebar > row {
        padding: 6px 8px; margin: 1px 0; border-radius: 9px;
      }
      list.navigation-sidebar > row { min-height: 26px; }
      list.navigation-sidebar > row.polyvibe-header { min-height: 0; padding: 14px 8px 4px 8px; }

      """
    guard !increasedContrast else {
      // The accent is not left to the theme: its words and its icon are white. Nor are a question's
      // answers, which it joins, some of their borders left out, in a window that draws its own bar.
      return surfaces + """
        button.customButton.polyvibe-accent { background: \(accentFill); color: white; }
        button.customButton.polyvibe-accent:disabled { background: none; }
        window.csd .dialog-action-area button { border-style: solid; border-radius: 5px; }

        """
    }
    let accent = "#3584E4"
    func ink(_ percent: Int) -> String {
      "alpha(currentColor, 0.\(percent < 10 ? "0" : "")\(percent))"
    }
    return surfaces + """
      headerbar {
        background: \(hex(.sidebar)); color: \(text); border: none; box-shadow: none;
        min-height: 46px; padding: 0 6px;
      }
      headerbar > windowhandle > box { border: none; box-shadow: none; }
      window:backdrop headerbar { background: \(hex(.sidebar)); }
      headerbar.polyvibe-plain, window:backdrop headerbar.polyvibe-plain { background: none; }
      headerbar button, headerbar menubutton > button {
        background: none; border: none; box-shadow: none; border-radius: 9px;
        min-width: 34px; min-height: 34px; padding: 0; margin: 0 1px;
      }
      headerbar button.polyvibe-quick-open {
        background: \(ink(7)); font-weight: normal; min-width: 216px; min-height: 32px;
        padding: 0 12px;
      }
      headerbar button.polyvibe-requests { padding: 0 10px; }
      headerbar button.polyvibe-quick-open:hover { background: \(ink(10)); }
      headerbar button.polyvibe-quick-open:active { background: \(ink(16)); }
      headerbar button:hover, headerbar menubutton > button:hover { background: \(ink(7)); }
      headerbar button:active, headerbar menubutton > button:active,
      headerbar menubutton > button:checked { background: \(ink(16)); }
      headerbar popover button {
        background: \(ink(10)); min-width: 16px; min-height: 24px; padding: 5px 10px; margin: 0;
      }
      headerbar popover button.link { min-height: 0; padding: 0; }
      headerbar popover button:hover { background: \(ink(15)); }
      headerbar popover button:active { background: \(ink(30)); }
      windowcontrols > button, windowcontrols > button:hover, windowcontrols > button:active {
        background: none; min-width: 24px; min-height: 24px; padding: 0 3px; margin: 11px 0;
      }
      windowcontrols > button > image {
        background: \(ink(10)); border-radius: 99px; padding: 4px; min-width: 16px;
        min-height: 16px;
      }
      windowcontrols > button:hover > image { background: \(ink(15)); }
      windowcontrols > button:active > image { background: \(ink(30)); }

      button, button.customButton, dropdown > button {
        background: \(ink(10)); border: none; box-shadow: none; border-radius: 9px;
      }
      button:hover, button.customButton:hover, dropdown > button:hover {
        background: \(ink(15));
      }
      button:active, button:checked, button.customButton:active, dropdown > button:active,
      dropdown > button:checked { background: \(ink(30)); }
      button:disabled { opacity: 0.5; }
      button.customButton:disabled { opacity: 1; background: \(ink(7)); }
      button.customButton.polyvibe-subtle:disabled { background: none; }
      button.flat, button.customButton.flat, button.polyvibe-subtle,
      button.customButton.polyvibe-subtle {
        background: none;
      }
      button.flat:hover, button.polyvibe-subtle:hover { background: \(ink(7)); }
      button.flat:active, button.flat:checked, button.polyvibe-subtle:active { background: \(ink(16)); }
      button.customButton.polyvibe-subtle:hover { background: \(ink(7)); }
      button.customButton.polyvibe-subtle:active { background: \(ink(16)); }
      button.suggested-action { background: \(accentFill); color: white; }
      button.suggested-action label { color: white; }
      button.suggested-action:hover { background: #2569BD; }
      button.suggested-action:active { background: #1B5FB4; }
      button.customButton.polyvibe-accent { background: \(accentFill); color: white; }
      button.customButton.polyvibe-accent:hover { background: #2569BD; }
      button.customButton.polyvibe-accent:active { background: #1B5FB4; }
      button.customButton.polyvibe-accent:disabled { background: \(ink(7)); color: \(text); }
      button:focus-visible, button.customButton:focus-visible {
        outline: 2px solid alpha(\(accent), 0.7); outline-offset: 0;
      }

      .polyvibe-tab button, .polyvibe-tab button:checked { background: none; font-weight: normal; }
      .polyvibe-tab button:hover { background: \(ink(7)); }
      .polyvibe-tab button:active { background: \(ink(16)); }
      .polyvibe-field:focus-within { border-color: alpha(\(accent), 0.7); }

      .polyvibe-tabs { background: \(ink(10)); border-radius: 9px; padding: 3px; }
      .polyvibe-tabs.polyvibe-choice button { padding: 3px 14px; }
      .polyvibe-tabs button {
        background: none; border: none; box-shadow: none; border-radius: 6px; padding: 4px 1px;
        min-height: 0; min-width: 0;
      }
      .polyvibe-tabs button:hover { background: \(ink(7)); }
      .polyvibe-tabs button:checked {
        background: \(isDark ? "#55555A" : "#FFFFFF");
        box-shadow: 0 1px 3px 1px alpha(black, 0.07);
      }

      entry {
        background: \(ink(10)); border: none; box-shadow: none; border-radius: 9px;
        min-height: 34px; padding: 0 9px;
      }
      entry:focus-within {
        outline: 2px solid alpha(\(accent), 0.7); outline-offset: -2px;
      }

      switch {
        background: \(ink(15)); border: none; box-shadow: none; border-radius: 14px; padding: 3px;
        color: \(text);
      }
      switch:disabled { opacity: 0.5; }
      switch:hover { background: \(ink(20)); }
      switch:checked { background: \(accent); }
      switch:checked:hover { background: #4A90E6; }
      switch > slider {
        background: white; border: none; border-radius: 99px; min-width: 20px; min-height: 20px;
        margin: 0; box-shadow: 0 2px 4px alpha(black, 0.2);
      }

      listview.navigation-sidebar > row:hover, list.navigation-sidebar > row:hover {
        background: \(ink(7));
      }
      list.navigation-sidebar > row.polyvibe-header:hover { background: none; }
      listview.navigation-sidebar > row:selected, list.navigation-sidebar > row:selected {
        background: \(ink(10)); color: \(text);
      }
      popover > contents { border-radius: 12px; }
      paned > separator { background: \(stroke); min-width: 1px; border: none; }

      """
  }

  /// White reads on it at 4.5:1, which it does not on GNOME's own blue.
  private static let accentFill = "#2A73CC"
}
