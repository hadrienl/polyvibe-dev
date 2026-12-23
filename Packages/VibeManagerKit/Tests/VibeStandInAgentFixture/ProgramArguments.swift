import Foundation

#if os(Windows)
  import WinSDK
#endif

/// The arguments as the C runtime reads them, which is how the published CLIs do on Windows
/// (`Scripts/ci/check-agent-hooks.py`): between quotes, `""` is one quote and the argument goes on.
/// Swift takes them from `CommandLineToArgvW`, for which it ends there.
enum ProgramArguments {
  static var all: [String] {
    #if os(Windows)
      guard let line = GetCommandLineW() else { return CommandLine.arguments }
      return parse(Array(String(decodingCString: line, as: UTF16.self).unicodeScalars))
    #else
      CommandLine.arguments
    #endif
  }

  static func parse(_ line: [Unicode.Scalar]) -> [String] {
    var arguments: [String] = []
    var index = 0
    // The program's name: a quote only starts and ends it.
    var name = String.UnicodeScalarView()
    var quoted = false
    while index < line.count, quoted || (line[index] != " " && line[index] != "\t") {
      if line[index] == "\"" { quoted.toggle() } else { name.append(line[index]) }
      index += 1
    }
    arguments.append(String(name))
    while true {
      while index < line.count, line[index] == " " || line[index] == "\t" { index += 1 }
      guard index < line.count else { return arguments }
      var argument = String.UnicodeScalarView()
      quoted = false
      while index < line.count, quoted || (line[index] != " " && line[index] != "\t") {
        var backslashes = 0
        while index < line.count, line[index] == "\\" {
          backslashes += 1
          index += 1
        }
        guard index < line.count, line[index] == "\"" else {
          argument.append(contentsOf: repeatElement("\\", count: backslashes))
          if backslashes == 0 {
            argument.append(line[index])
            index += 1
          }
          continue
        }
        argument.append(contentsOf: repeatElement("\\", count: backslashes / 2))
        if backslashes % 2 == 1 {
          argument.append("\"")
        } else if quoted, index + 1 < line.count, line[index + 1] == "\"" {
          argument.append("\"")
          index += 1
        } else {
          quoted.toggle()
        }
        index += 1
      }
      arguments.append(String(argument))
    }
  }
}
