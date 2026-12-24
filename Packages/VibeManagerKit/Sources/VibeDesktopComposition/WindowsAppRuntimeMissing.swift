import Foundation

/// What Polyvibe says on Windows when the Windows App Runtime 1.5, which draws its windows, is not on
/// the computer: the installer puts it there, the portable archive does not carry it (#514). Shown
/// before any window can be, in a message of Windows' own.
public enum WindowsAppRuntimeMissing {
  /// Microsoft's page of the versions that are no longer the latest, at 1.5's place.
  public static let page = URL(
    string:
      "https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads-archive#windows-app-sdk-15"
  )!

  public static var title: String {
    String(localized: "Windows App Runtime 1.5 is not installed", bundle: .module)
  }

  public static var message: String {
    String(
      localized:
        "Polyvibe needs this Microsoft component to open. On Microsoft's page, under Windows App SDK 1.5, download the x64 installer and run it, then open Polyvibe again.",
      bundle: .module)
  }

  public static var question: String {
    String(localized: "Open Microsoft's page?", bundle: .module)
  }
}
