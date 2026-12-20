import Foundation

public enum DesktopThemeLabels {
  public static let create = SettingsText.localized(
    LocalizedStringResource("Create My Theme", bundle: .module))
  public static let importTheme = SettingsText.localized(
    LocalizedStringResource("Import a Theme…", bundle: .module))
  public static let prompt = SettingsText.localized(
    LocalizedStringResource("Describe the theme you want", bundle: .module))
  public static let name = SettingsText.localized(
    LocalizedStringResource("Name of the theme", bundle: .module))
  public static let save = SettingsText.localized(
    LocalizedStringResource("Save and Apply the Theme", bundle: .module))
  public static let cancel = SettingsText.localized(
    LocalizedStringResource("Cancel", bundle: .module))
  public static let light = SettingsText.localized(
    LocalizedStringResource("Light", bundle: .module))
  public static let dark = SettingsText.localized(LocalizedStringResource("Dark", bundle: .module))
  public static let retry = SettingsText.localized(
    LocalizedStringResource("Check Again", bundle: .module))
  public static let noAgent = SettingsText.localized(
    LocalizedStringResource("No agent can make a theme now", bundle: .module))
}
