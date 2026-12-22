import Foundation

// Declared outside the Mac only: Foundation has no string catalogs there (#483), and the same API
// comes from VibeLocalizationCompat.
@_exported import VibeLocalizationCompat

extension LocalizedStringResource.BundleDescription {
  /// This module's catalogs, compiled by `Scripts/compile-xcstrings.py` next to the executable.
  static var module: Self { .target("VibeDesktopComposition") }
}
