/// View › Zoom In, Zoom Out and Actual Size (#229). `VibeUI` reads them from a key press.
public enum ZoomCommand: Equatable, Sendable {
  case zoomIn, zoomOut, actualSize
}
