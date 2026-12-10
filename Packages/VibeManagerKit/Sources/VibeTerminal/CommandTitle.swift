import Foundation

/// A short title for a command line, for a tab (#43): what each platform's inspector of a side
/// terminal's shell shows of the command it runs.
enum CommandTitle {
  /// Programs that run a script: the script is what the user asked for.
  static let interpreters: Set<String> = [
    "node", "python", "python3", "ruby", "perl", "php", "bash", "sh", "zsh", "deno", "bun",
  ]
  static let maximumLength = 40

  static func make(_ arguments: [String]) -> String? {
    var words = arguments
    guard let first = words.first else { return nil }
    words[0] = programName(first)
    // `node /usr/local/bin/npm run dev` is `npm run dev`; `python3 -m http.server` stays as it is.
    if interpreters.contains(words[0]), words.count > 1, !words[1].hasPrefix("-") {
      words.removeFirst()
      words[0] = programName(words[0])
    }
    let title = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { return nil }
    guard title.count > maximumLength else { return title }
    return String(title.prefix(maximumLength - 1)) + "…"
  }

  /// The last component of a program's path. On Windows (#504), either slash separates folders,
  /// and `.exe` is left out as `cmd.exe` leaves it out of what is typed: `C:\Program Files\nodejs\
  /// node.exe` is `node`, and npm's `npm-cli.js` is `npm`.
  static func programName(_ path: String) -> String {
    #if os(Windows)
      let name =
        path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init)
        ?? path
      let lowercased = name.lowercased()
      if lowercased.hasSuffix(".exe") { return String(name.dropLast(4)) }
      // `npm.cmd` runs `node …\npm\bin\npm-cli.js`: the user typed `npm`, as on the Mac.
      if lowercased.hasSuffix("-cli.js") { return String(name.dropLast(7)) }
      return name
    #else
      return (path as NSString).lastPathComponent
    #endif
  }
}
