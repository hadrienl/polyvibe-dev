#if !canImport(Darwin)
  // Windows and Linux (#483, #502): Foundation has no string catalogs there. The same API comes
  // from VibeLocalizationCompat. The Mac's `String(localized:bundle: .module)` names the
  // resource bundle SwiftPM generates, unchanged.
  @_exported import VibeLocalizationCompat

  extension LocalizedStringResource.BundleDescription {
    /// This module's catalogs, compiled by `Scripts/compile-xcstrings.py` next to the executable.
    static var module: Self { .target("VibeTerminal") }
  }
#endif
