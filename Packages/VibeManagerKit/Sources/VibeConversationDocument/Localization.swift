import Foundation

#if !canImport(Darwin)
  // Windows and Linux (#483): Foundation has no string catalogs there. The same API comes from
  // VibeLocalizationCompat, for every file of this module and every module that imports it.
  @_exported import VibeLocalizationCompat
#endif

extension LocalizedStringResource.BundleDescription {
  #if canImport(Darwin)
    /// This module's resource bundle, where its string catalog is compiled. A string declared
    /// without it is looked up in the application's catalog instead, and is never translated.
    static var module: Self { .atURL(Bundle.module.bundleURL) }
  #else
    /// This module's catalogs, compiled by `Scripts/compile-xcstrings.py` next to the executable.
    static var module: Self { .target("VibeConversationDocument") }
  #endif
}
