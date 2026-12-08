/// The command line that runs a Windows batch file — a `.cmd` or a `.bat`, such as the shim npm
/// installs for `claude` or `codex` — through `cmd.exe`, every argument reaching the program the
/// script forwards `%*` to exactly as given (#487).
///
/// `CreateProcessW` runs a batch file it is handed through `cmd.exe` by itself, with the command
/// line quoted for the C runtime, which `cmd.exe` does not read: an argument holding `&` or `|`
/// would run a command of its own (CVE-2024-24576, "BatBadBut"). So a batch file is never handed
/// to it: `BoundedProcess` starts the system's `cmd.exe` with this command line instead, which is
/// what Rust's standard library writes since that vulnerability.
///
/// - `cmd.exe /e:ON /v:OFF /d /c "…"`: command extensions on, which the `%` below relies on;
///   delayed expansion off, so `!` is plain; no `AutoRun` from the registry; and the whole line in
///   one pair of quotes, which `/c` strips.
/// - The script's path between quotes, a `%` in it kept as below. A path holding a quote, or
///   ending in a backslash, names no file Windows can hold and is refused; so is a relative one,
///   which `cmd.exe` would look for in the child's folder — the project — rather than where it was
///   found.
/// - An argument is quoted unless it is made only of letters, digits and `#$*+-./:?@\_`: inside
///   quotes `&`, `|`, `<`, `>`, `^` and `(` are plain to `cmd.exe`. A quote is doubled, which
///   both `cmd.exe` and the C runtime of the program behind the script read as one quote; the
///   backslashes before it are doubled, as the C runtime asks.
/// - A `%` is followed by `%cd:~,%`, the empty substring of a variable that always exists: the
///   line is expanded once, and `%PATH%` reaches the program as written rather than expanded.
/// - A carriage return, a line feed or a nul cannot reach the program at all: `cmd.exe` ends the
///   command there. Such an argument is refused rather than sent cut short.
/// - `cmd.exe` reads 8191 characters of a command at most: a longer line is refused, so that a long
///   prompt is never cut or turned into "The command line is too long".
///
/// Pure, and compiled on every platform, so that the Mac and Linux check the text too; only
/// Windows runs it.
public enum BatchFileCommandLine {
  public enum Failure: Error, Equatable, Sendable {
    /// The path of the script holds a quote, ends in a backslash or is not absolute.
    case invalidScriptPath
    /// An argument holds a character `cmd.exe` cannot pass on: a carriage return, a line feed or a
    /// nul.
    case argumentNotPassable
    /// The line is longer than `cmd.exe` reads.
    case tooLong
  }

  /// The longest command `cmd.exe` reads, in UTF-16 units.
  public static let maximumLength = 8191

  /// Whether Windows would run `path` through `cmd.exe`: its extension is `.cmd` or `.bat`,
  /// whatever its case, and whatever trailing dots or spaces Windows drops from a name.
  public static func isBatchFile(_ path: String) -> Bool {
    var name = Substring(path)
    while let last = name.last, last == "." || last == " " { name = name.dropLast() }
    let lowered = name.lowercased()
    return lowered.hasSuffix(".cmd") || lowered.hasSuffix(".bat")
  }

  /// The full command line, `cmd.exe` included, that runs `script` with `arguments`.
  public static func make(script: String, arguments: [String]) throws -> String {
    guard !script.contains("\""), !script.hasSuffix("\\"), !script.contains("\0"),
      isAbsolute(script)
    else {
      throw Failure.invalidScriptPath
    }
    // A `%` in the path is kept from expansion as in an argument; `cmd.exe` then finds the file.
    let path = script.replacingOccurrences(of: "%", with: "%%cd:~,%")
    var line = #"cmd.exe /e:ON /v:OFF /d /c ""# + "\"" + path + "\""
    for argument in arguments {
      line += " "
      line += try quoted(argument)
    }
    line += "\""
    guard line.utf16.count <= maximumLength else { throw Failure.tooLong }
    return line
  }

  /// A drive's root (`C:\`, `C:/`) or a share (`\\server\share`); `\\?\` paths, which `cmd.exe`
  /// does not take, are not.
  static func isAbsolute(_ path: String) -> Bool {
    let scalars = Array(path.unicodeScalars.prefix(3))
    if path.hasPrefix(#"\\?\"#) || path.hasPrefix(#"\\.\"#) { return false }
    if path.hasPrefix(#"\\"#) { return path.count > 2 }
    guard scalars.count == 3, scalars[0].isASCII, scalars[0].properties.isAlphabetic,
      scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/"
    else { return false }
    return true
  }

  /// One argument as `cmd.exe`, then the C runtime of the program behind the script, read it back.
  public static func quoted(_ argument: String) throws -> String {
    let scalars = argument.unicodeScalars
    guard !scalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
      throw Failure.argumentNotPassable
    }
    let unquoted: Set<Unicode.Scalar> = [
      "#", "$", "*", "+", "-", ".", "/", ":", "?", "@", "\\", "_",
    ]
    // Empty, it would vanish; ending in a backslash, it would escape a quote a script adds around
    // `%~1`.
    var quote = scalars.isEmpty || scalars.last == "\\"
    for scalar in scalars {
      let plainASCII =
        scalar.isASCII
        && (("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
          || ("0"..."9").contains(scalar) || unquoted.contains(scalar))
      if (scalar.isASCII && !plainASCII) || scalar.properties.generalCategory == .control {
        quote = true
      }
    }
    var result = quote ? "\"" : ""
    var backslashes = 0
    for scalar in scalars {
      if scalar == "\\" {
        backslashes += 1
        result.unicodeScalars.append(scalar)
        continue
      }
      if scalar == "\"" {
        // The backslashes before it doubled, and the quote doubled.
        result += String(repeating: "\\", count: backslashes)
        result += "\""
      } else if scalar == "%" {
        result += "%%cd:~,"
      }
      backslashes = 0
      result.unicodeScalars.append(scalar)
    }
    if quote {
      // The backslashes before the closing quote doubled, so that it stays a quote.
      result += String(repeating: "\\", count: backslashes) + "\""
    }
    return result
  }
}
