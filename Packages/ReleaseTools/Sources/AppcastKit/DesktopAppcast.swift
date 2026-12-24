import Foundation

/// What `Scripts/sign-desktop-update.py` says of an update of Windows or Linux, attached to the
/// release as `Polyvibe-<version>-<platform>.update.json` (#515).
public struct DesktopUpdateItem: Codable, Equatable, Sendable {
  public enum Platform: String, CaseIterable, Codable, Sendable {
    case windows = "windows-x64"
    case linux = "linux-x86_64"
  }

  public var version: String
  public var build: String
  public var platform: Platform
  /// The name of the asset: the installer, the AppImage.
  public var archive: String
  public var length: Int
  public var sha256: String
  public var hostProtocol: Int
  /// The installer's signature on Windows; on Linux that of everything above.
  public var edSignature: String
}

/// The feeds of Windows and Linux (#515), computed in full from the published releases as the Mac's
/// is. Whatever is wrong with one of their items leaves that version out, and says so: it never
/// stops the Mac's feed, published by the same run.
public enum DesktopAppcast {
  /// WinSparkle knows no channel: a feed for the final versions, another one with the candidates.
  public static let windowsFeed = "appcast-windows.xml"
  public static let windowsUnstableFeed = "appcast-windows-unstable.xml"
  /// JSON: the Linux packages have no XML parser (ADR 0047, "Updates (#515)").
  public static let linuxFeed = "appcast-linux.json"

  public struct Result: Sendable {
    /// The contents of each feed, by its name.
    public var files: [String: String]
    public var skipped: [String]
  }

  struct Entry {
    var release: GitHubRelease
    var item: DesktopUpdateItem
    var version: ReleaseVersion
    var build: BuildNumber
    var archiveURL: String
    var channel: String? { release.prerelease ? "unstable" : nil }
  }

  /// - Parameter items: the `.update.json` of each release by tag, for each platform.
  public static func generate(
    releases: [GitHubRelease], items: [DesktopUpdateItem.Platform: [String: Data]]
  ) throws -> Result {
    var skipped: [String] = []
    var chosen: [DesktopUpdateItem.Platform: [Entry]] = [:]
    for platform in DesktopUpdateItem.Platform.allCases {
      var entries: [Entry] = []
      for release in releases where !release.draft {
        guard let data = items[platform]?[release.tagName] else { continue }
        do {
          entries.append(try entry(for: release, data: data, platform: platform))
        } catch {
          skipped.append("\(release.tagName), \(platform.rawValue): \(error), left out")
        }
      }
      chosen[platform] = select(entries)
    }
    let windows = chosen[.windows] ?? []
    return Result(
      files: [
        windowsFeed: xml(windows.filter { $0.channel == nil }, feed: windowsFeed),
        windowsUnstableFeed: xml(windows, feed: windowsUnstableFeed),
        linuxFeed: try json(chosen[.linux] ?? []),
      ], skipped: skipped)
  }

  private struct Problem: Error, CustomStringConvertible {
    var description: String
  }

  private static func entry(
    for release: GitHubRelease, data: Data, platform: DesktopUpdateItem.Platform
  ) throws -> Entry {
    let item: DesktopUpdateItem
    do {
      item = try JSONDecoder().decode(DesktopUpdateItem.self, from: data)
    } catch {
      throw Problem(description: "unreadable item")
    }
    guard item.platform == platform, release.tagName == "v\(item.version)" else {
      throw Problem(
        description: "the item describes \(item.version) for \(item.platform.rawValue)")
    }
    guard let version = ReleaseVersion(item.version), let build = BuildNumber(item.build) else {
      throw Problem(description: "\(item.version) (\(item.build)) is not a version")
    }
    guard item.archive.hasSuffix(platform == .windows ? ".exe" : ".AppImage"),
      let asset = release.assets.first(where: { $0.name == item.archive })
    else { throw Problem(description: "no asset \(item.archive)") }
    guard asset.size == item.length else {
      throw Problem(
        description: "the item gives \(item.length) bytes, \(item.archive) has \(asset.size)")
    }
    return Entry(
      release: release, item: item, version: version, build: build,
      archiveURL: asset.browserDownloadURL)
  }

  /// The order and the numbers of the Mac's feed.
  private static func select(_ entries: [Entry]) -> [Entry] {
    var counts: [Bool: Int] = [:]
    return entries.sorted {
      if $0.build != $1.build { return $0.build > $1.build }
      if $0.version != $1.version { return $0.version > $1.version }
      return $0.release.tagName < $1.release.tagName
    }.filter { entry in
      counts[entry.release.prerelease, default: 0] += 1
      return counts[entry.release.prerelease, default: 0] <= Appcast.entriesPerChannel
    }
  }

  // MARK: - Windows

  private static func xml(_ entries: [Entry], feed: String) -> String {
    let escaped = AppcastWriter.escaped
    var lines = [
      #"<?xml version="1.0" encoding="utf-8"?>"#,
      #"<rss version="2.0" xmlns:sparkle="\#(AppcastWriter.sparkleNamespace)">"#,
      "  <channel>",
      "    <title>Polyvibe</title>",
      "    <link>https://polyvibe.dev/\(feed)</link>",
      "    <language>en</language>",
    ]
    for entry in entries {
      let (item, page) = (entry.item, escaped(entry.release.htmlURL))
      lines += [
        "    <item>",
        "      <title>\(escaped("Polyvibe \(item.version)"))</title>",
        "      <link>\(page)</link>",
        "      <sparkle:version>\(entry.build.description)</sparkle:version>",
        "      <sparkle:shortVersionString>\(escaped(item.version))</sparkle:shortVersionString>",
        // No minimumSystemVersion: Windows tells a program whose manifest does not name Windows 10
        // that it runs on Windows 8, and WinSparkle would drop every version. Polyvibe only runs
        // where that minimum is met, and the installer checks it again (installer.iss).
      ]
      if let date = entry.release.publishedAt.flatMap(AppcastWriter.date) {
        lines.append("      <pubDate>\(AppcastWriter.rfc822(date))</pubDate>")
      }
      if let notes = entry.release.body.flatMap(ReleaseNotes.html(of:)) {
        lines.append("      <description>\(AppcastWriter.cdata(notes))</description>")
      } else {
        lines.append("      <sparkle:releaseNotesLink>\(page)</sparkle:releaseNotesLink>")
      }
      lines += [
        "      <enclosure url=\"\(escaped(entry.archiveURL))\" length=\"\(item.length)\""
          + " type=\"application/octet-stream\" sparkle:os=\"windows-x64\""
          + " sparkle:edSignature=\"\(escaped(item.edSignature))\"/>",
        "    </item>",
      ]
    }
    lines += ["  </channel>", "</rss>"]
    return lines.joined(separator: "\n") + "\n"
  }

  // MARK: - Linux

  /// `UpdateFeed` of `VibeDesktopComposition` reads it.
  private struct Feed: Encodable {
    struct Item: Encodable {
      var version, build: String
      var channel: String?
      var hostProtocol: Int
      var archive: String
      var length: Int
      var sha256, edSignature: String
      var notes: String?
    }
    var items: [Item]
  }

  private static func json(_ entries: [Entry]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let feed = Feed(
      items: entries.map { entry in
        let item = entry.item
        return Feed.Item(
          version: item.version, build: item.build, channel: entry.channel,
          hostProtocol: item.hostProtocol, archive: entry.archiveURL, length: item.length,
          sha256: item.sha256, edSignature: item.edSignature,
          notes: entry.release.body.flatMap(ReleaseNotes.publicMarkdown(of:)))
      })
    return String(decoding: try encoder.encode(feed), as: UTF8.self) + "\n"
  }
}
