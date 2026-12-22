import Foundation
import Testing
import VibeApplication

@testable import VibeDesktopSpeech

@Suite("What reading aloud downloads on Linux", .timeLimit(.minutes(1)))
struct PiperReleaseTests {
  @Test("Every file is pinned, from the two sites the settings name")
  func pinned() throws {
    var files = PiperRelease.voices.values.flatMap { [$0.model, $0.configuration] }
    for python in PiperRelease.pythons {
      let packages = try #require(PiperRelease.packages(python: python))
      #expect(packages.count == 7)
      let tag = "cp" + python.replacingOccurrences(of: ".", with: "")
      #expect(packages.count { $0.url.lastPathComponent.contains("-\(tag)-\(tag)-") } == 2)
      files += packages
    }
    #expect(PiperRelease.packages(python: "3.11") == nil)
    for file in files {
      #expect(file.url.scheme == "https")
      #expect(["files.pythonhosted.org", "huggingface.co"].contains(file.url.host))
      #expect(file.size > 0)
      #expect(file.sha256.count == 64 && file.sha256.allSatisfy { $0.isHexDigit })
    }
    // French and English at least; every voice says its licence.
    #expect(PiperRelease.voices[.french] != nil && PiperRelease.voices[.english] != nil)
    #expect(PiperRelease.voices.values.allSatisfy { !$0.license.isEmpty })
  }

  @Test("Python is found by its version, the system's before the user's, or not at all")
  func python() {
    func find(_ present: String...) -> [String] {
      PiperPython.all(environment: ["PATH": "/home/me/bin:relative:/usr/bin"]) {
        present.contains($0)
      }.map(\.path)
    }
    #expect(
      find("/usr/bin/python3.12", "/usr/bin/python3.14")
        == ["/usr/bin/python3.12", "/usr/bin/python3.14"])
    // A version manager's stand-in never goes before the system's, whatever its version.
    #expect(
      find("/home/me/bin/python3.12", "/usr/local/bin/python3.13")
        == ["/usr/local/bin/python3.13", "/home/me/bin/python3.12"])
    #expect(find("/usr/bin/python3", "/usr/bin/python3.11", "relative/python3.12").isEmpty)
  }
}
