import Foundation

/// A Python of the system that Piper's packages are built for (#511): used as it is, nothing is
/// installed in it.
struct PiperPython: Equatable, Sendable {
  let path: String
  /// "3.12".
  let version: String

  /// Looked for by its full name, `python3.12`, which every distribution gives it: the version is
  /// known without running it, and one beside the system's default does too.
  static func find(
    in folders: [String],
    isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
  ) -> PiperPython? {
    for version in PiperRelease.pythons {
      for folder in folders where folder.hasPrefix("/") {
        let path = folder + "/python" + version
        if isExecutable(path) { return PiperPython(path: path, version: version) }
      }
    }
    return nil
  }

  /// The system's folders before the user's own.
  static func folders(environment: [String: String]) -> [String] {
    ["/usr/bin", "/usr/local/bin"]
      + (environment["PATH"] ?? "").split(separator: ":").map(String.init)
  }

  /// Without the user's packages, variables and current folder (`-I`), nor the packages the
  /// distribution installed (`-S`): the standard library alone, and what `script` adds.
  static func arguments(script: String, _ arguments: [String]) -> [String] {
    ["-I", "-S", "-X", "utf8", "-c", script] + arguments
  }

  /// Unpacks the archives into the first argument. `extractall` keeps every file inside it.
  static let unpack = """
    import sys, zipfile
    for archive in sys.argv[2:]:
        with zipfile.ZipFile(archive) as wheel:
            wheel.extractall(sys.argv[1])
    """

  /// Runs Piper from the folder given first, the rest being its own arguments.
  static let run = """
    import runpy, sys
    sys.path.insert(0, sys.argv.pop(1))
    runpy.run_module("piper_tts", run_name="__main__", alter_sys=True)
    """
}
