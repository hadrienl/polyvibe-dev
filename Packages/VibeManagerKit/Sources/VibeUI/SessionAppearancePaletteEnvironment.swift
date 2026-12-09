import SwiftUI
import VibeDomain

// Out of SessionAppearancePaletteModel, which is in VibePresentation (#492).
extension EnvironmentValues {
  /// The lists the pickers offer, for the views that are not handed a model (the templates).
  @Entry public var sessionAppearancePalette: SessionAppearancePalette = .default
}
