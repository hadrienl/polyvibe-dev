import Foundation
import VibeApplication

/// What Windows says of an agent whose command is nowhere, without starting anything (#880).
enum AgentSearchHints {
  static func hints(
    for specification: CommandLineAgentSpecification, environment: [String: String]
  ) -> [AgentSearchHint] {
    #if os(Windows)
      var hints: [AgentSearchHint] = []
      // Windows keeps a folder of data per application of the Store installed.
      if let packages = AgentSearchEnvironment.expanded(
        "%LOCALAPPDATA%\\Packages\\", in: environment),
        specification.desktopPackageFamilies.contains(where: {
          FileManager.default.fileExists(atPath: packages + $0)
        })
      {
        hints.append(.desktopApplication)
      }
      if WindowsRegistry.hasLinuxDistribution() { hints.append(.wsl) }
      return hints
    #else
      return []
    #endif
  }
}
