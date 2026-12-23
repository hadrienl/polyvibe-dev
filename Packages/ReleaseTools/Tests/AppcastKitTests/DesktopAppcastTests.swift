import Foundation
import Testing

@testable import AppcastKit

@Suite("The feeds of Windows and Linux")
struct DesktopAppcastTests {
  private static func release(
    _ version: String, candidate: Bool = false, draft: Bool = false, size: Int = 10
  ) -> GitHubRelease {
    GitHubRelease(
      tagName: "v\(version)", draft: draft, prerelease: candidate,
      htmlURL: "https://example.org/v\(version)", publishedAt: "2026-12-23T10:00:00Z",
      body: "Faster & better\n\(ReleaseNotes.marker)\nchecks",
      assets: ["windows-x64-setup.exe", "linux-x86_64.AppImage"].map {
        GitHubRelease.Asset(
          name: "Polyvibe-\($0)", size: size, browserDownloadURL: "https://example.org/\(version)/\($0)")
      })
  }

  private static func item(
    _ version: String, _ build: String, _ platform: DesktopUpdateItem.Platform
  ) throws -> Data {
    try JSONEncoder().encode(
      DesktopUpdateItem(
        version: version, build: build, platform: platform,
        archive: platform == .windows
          ? "Polyvibe-windows-x64-setup.exe" : "Polyvibe-linux-x86_64.AppImage",
        length: 10, sha256: "ab", hostProtocol: 1, edSignature: "c2ln"))
  }

  private static func generate(
    _ releases: [GitHubRelease], _ versions: [(String, String)]
  ) throws -> DesktopAppcast.Result {
    var items: [DesktopUpdateItem.Platform: [String: Data]] = [:]
    for platform in DesktopUpdateItem.Platform.allCases {
      for (version, build) in versions {
        items[platform, default: [:]]["v\(version)"] = try item(version, build, platform)
      }
    }
    return try DesktopAppcast.generate(releases: releases, items: items)
  }

  @Test("Final versions in one Windows feed, candidates as well in the other, channels on Linux")
  func channels() throws {
    let result = try Self.generate(
      [
        Self.release("2.0.0"), Self.release("2.1.0-rc.1", candidate: true),
        Self.release("3.0.0", draft: true),
      ], [("2.0.0", "10.1"), ("2.1.0-rc.1", "12"), ("3.0.0", "20")])
    let stable = try #require(result.files[DesktopAppcast.windowsFeed])
    let unstable = try #require(result.files[DesktopAppcast.windowsUnstableFeed])
    let linux = try #require(result.files[DesktopAppcast.linuxFeed])
    #expect(stable.contains("<sparkle:version>10.1<") && !stable.contains("2.1.0-rc.1"))
    #expect(unstable.contains("2.0.0") && unstable.contains("2.1.0-rc.1"))
    #expect(stable.contains(#"sparkle:os="windows-x64" sparkle:edSignature="c2ln""#))
    #expect(stable.contains("Faster &amp; better") && !stable.contains("checks"))
    // WinSparkle would drop every version: it is told that it runs on Windows 8.
    #expect(!stable.contains("minimumSystemVersion"))
    for feed in result.files.values { #expect(!feed.contains("3.0.0")) }
    let parsed = try #require(
      JSONSerialization.jsonObject(with: Data(linux.utf8)) as? [String: [[String: Any]]])
    let items = try #require(parsed["items"])
    #expect(items.map { $0["version"] as? String } == ["2.1.0-rc.1", "2.0.0"])
    #expect(items.map { $0["channel"] as? String } == ["unstable", nil])
    #expect(items.last?["notes"] as? String == "Faster & better")
    #expect(XMLParser(data: Data(unstable.utf8)).parse())
  }

  @Test("An item that contradicts its release is left out, and stops nothing")
  func contradictions() throws {
    let result = try Self.generate(
      [Self.release("2.0.0"), Self.release("2.1.0", size: 11)], [("2.0.0", "10"), ("2.1.0", "x")])
    #expect(result.skipped.count == 2)
    for feed in result.files.values { #expect(feed.contains("2.0.0") && !feed.contains("2.1.0")) }
    let wrong = try DesktopAppcast.generate(
      releases: [Self.release("2.0.0")],
      items: [
        .linux: ["v2.0.0": Data("{".utf8)], .windows: ["v2.0.0": try Self.item("2.0.0", "1", .linux)],
      ])
    #expect(wrong.skipped.count == 2)
  }
}
