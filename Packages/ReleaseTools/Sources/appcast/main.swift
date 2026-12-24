import AppcastKit
import Foundation

// appcast --releases releases.json --items <directory> --output appcast.xml
//
// Writes the Sparkle feed of the published releases. `releases.json` is the output of
// `gh api --paginate --slurp repos/<owner>/<repository>/releases`; the directory holds the
// `.appcast.json` of each release, named `<tag>.json`.
//
// With `--desktop-items <directory> --desktop-output <directory>`, writes the feeds of Windows and
// Linux too (#515), from `<directory>/<platform>/<tag>.json`.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("appcast: \(message)\n".utf8))
  exit(1)
}

let usage = """
  usage: appcast --releases <releases.json> --items <directory> --output <appcast.xml> \
  [--desktop-items <directory> --desktop-output <directory>]
  """
var options: [String: String] = [:]
var arguments = CommandLine.arguments.dropFirst()
while let name = arguments.popFirst() {
  let names = ["--releases", "--items", "--output", "--desktop-items", "--desktop-output"]
  guard names.contains(name), let value = arguments.popFirst() else { fail(usage) }
  options[name] = value
}
guard let releasesPath = options["--releases"], let itemsPath = options["--items"],
  let outputPath = options["--output"]
else {
  fail(usage)
}

do {
  let releases = try Data(contentsOf: URL(fileURLWithPath: releasesPath))
  let items = try AppcastItem.files(in: URL(fileURLWithPath: itemsPath, isDirectory: true))
  let result = try Appcast.generate(releasesJSON: releases, items: items)
  for reason in result.skipped {
    FileHandle.standardError.write(Data("appcast: \(reason)\n".utf8))
  }
  try Data(result.xml.utf8).write(to: URL(fileURLWithPath: outputPath), options: .atomic)
  let versions = result.entries.map(\.item.version)
  print("appcast: \(versions.count) item(s) written to \(outputPath)", terminator: "")
  print(versions.isEmpty ? "" : ": " + versions.joined(separator: ", "))

  // After the Mac's, already written.
  if let itemsPath = options["--desktop-items"], let outputPath = options["--desktop-output"] {
    let root = URL(fileURLWithPath: itemsPath, isDirectory: true)
    var items: [DesktopUpdateItem.Platform: [String: Data]] = [:]
    for platform in DesktopUpdateItem.Platform.allCases {
      let folder = root.appendingPathComponent(platform.rawValue, isDirectory: true)
      guard FileManager.default.fileExists(atPath: folder.path) else { continue }
      items[platform] = try AppcastItem.files(in: folder)
    }
    let result = try DesktopAppcast.generate(
      releases: GitHubRelease.decodeList(from: releases), items: items)
    for reason in result.skipped {
      FileHandle.standardError.write(Data("appcast: \(reason)\n".utf8))
    }
    for (name, text) in result.files.sorted(by: { $0.key < $1.key }) {
      let file = URL(fileURLWithPath: outputPath, isDirectory: true).appendingPathComponent(name)
      try Data(text.utf8).write(to: file, options: .atomic)
      print("appcast: \(file.path)")
    }
  }
} catch {
  fail(String(describing: error))
}
