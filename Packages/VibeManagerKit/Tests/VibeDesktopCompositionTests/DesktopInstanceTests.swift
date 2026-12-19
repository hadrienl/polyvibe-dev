import Foundation
import Testing

@testable import VibeDesktopComposition

@Suite("Each data folder under an identifier of its own (#493)")
struct DesktopInstanceTests {
  @Test("The application's data has the application's identifier")
  func ownIdentifier() {
    let identifier = DesktopEnvironment.applicationIdentifier(environment: [:])
    #expect(identifier == "com.hadrienl.VibeManager")
  }

  @Test("A copy on a folder of its own has an identifier of that folder, the same at each launch")
  func isolatedIdentifier() throws {
    let first = temporaryFolder().path
    let second = temporaryFolder().path
    let identifier = DesktopEnvironment.applicationIdentifier(environment: [
      "VIBE_DATA_DIRECTORY": first
    ])
    #expect(identifier.hasPrefix("com.hadrienl.VibeManager.Isolated.d"))
    #expect(
      identifier
        == DesktopEnvironment.applicationIdentifier(environment: ["VIBE_DATA_DIRECTORY": first]))
    #expect(
      identifier
        != DesktopEnvironment.applicationIdentifier(environment: ["VIBE_DATA_DIRECTORY": second]))
    // A D-Bus name: elements of letters, digits, `_` and `-`, none starting with a digit.
    for element in identifier.split(separator: ".") {
      let first = try #require(element.first)
      #expect(!first.isNumber)
      #expect(element.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
    }
    #expect(identifier.utf8.count <= 255)
  }

  @Test("The application's own folder, named, and a link to a folder keep their identifier")
  func sameFolderSameIdentifier() throws {
    let usual = DesktopEnvironment.dataLocation(environment: [:], defaultsSuite: nil).folder
    #expect(
      DesktopEnvironment.applicationIdentifier(environment: ["VIBE_DATA_DIRECTORY": usual.path])
        == "com.hadrienl.VibeManager")
    // Windows lets only an administrator, or developer mode, make a symbolic link.
    #if !os(Windows)
      let folder = temporaryFolder()
      let link = FileManager.default.temporaryDirectory
        .appendingPathComponent("desktop-instance-link-\(UUID().uuidString)")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
      defer { try? FileManager.default.removeItem(at: link) }
      let throughLink = DesktopEnvironment.applicationIdentifier(environment: [
        "VIBE_DATA_DIRECTORY": link.path
      ])
      let direct = DesktopEnvironment.applicationIdentifier(environment: [
        "VIBE_DATA_DIRECTORY": folder.path
      ])
      #expect(throughLink == direct)
      // The lock is the same one too: a second launch through the link is refused.
      #expect(
        DesktopEnvironment.hostLocation(environment: ["VIBE_DATA_DIRECTORY": link.path])
          == DesktopEnvironment.hostLocation(environment: ["VIBE_DATA_DIRECTORY": folder.path]))
    #endif
  }

  #if os(Windows)
    @Test("On Windows, a folder named in another case is the same folder, lock included")
    func caseIgnoredOnWindows() {
      let folder = temporaryFolder().path
      let upper = ["VIBE_DATA_DIRECTORY": folder.uppercased()]
      let lower = ["VIBE_DATA_DIRECTORY": folder.lowercased()]
      #expect(
        DesktopEnvironment.applicationIdentifier(environment: upper)
          == DesktopEnvironment.applicationIdentifier(environment: lower))
      #expect(
        DesktopEnvironment.hostLocation(environment: upper)
          == DesktopEnvironment.hostLocation(environment: lower))
    }
  #endif

  @Test("The hash is FNV-1a, sixteen hexadecimal digits")
  func hash() {
    #expect(DesktopEnvironment.stableHash("") == "cbf29ce484222325")
    #expect(DesktopEnvironment.stableHash("a") == "af63dc4c8601ec8c")
  }

  private func temporaryFolder() -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-instance-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }
}
