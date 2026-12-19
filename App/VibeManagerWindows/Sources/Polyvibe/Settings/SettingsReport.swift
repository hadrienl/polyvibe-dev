#if os(Linux) || os(Windows)
  import Foundation
  import SwiftCrossUI

  /// Opt-in diagnostics of the actual settings view's environment, for CI screenshots (#499).
  /// Contains only built-in page/row identifiers and the system appearance, never preference values.
  enum SettingsReport {
    static var requested: Bool {
      ProcessInfo.processInfo.environment["POLYVIBE_SETTINGS_REPORT"] != nil
    }

    @MainActor
    static func write(snapshot: SettingsSnapshot, dark: Bool) {
      guard let path = ProcessInfo.processInfo.environment["POLYVIBE_SETTINGS_REPORT"] else {
        return
      }
      let content: [String: Any] = [
        "dark": dark,
        "page": String(describing: snapshot.page),
        "pages": snapshot.groups.flatMap(\.pages).map { String(describing: $0) },
        "sections": snapshot.sections.map(\.id),
        "rows": snapshot.sections.flatMap(\.rows).map(\.id),
      ]
      guard let data = try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])
      else { return }
      try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
  }
#endif
