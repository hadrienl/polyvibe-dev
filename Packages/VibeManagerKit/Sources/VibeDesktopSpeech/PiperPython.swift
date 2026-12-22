import Foundation

/// A Python of the system that Piper's packages are built for (#511): used as it is, nothing is
/// installed in it.
struct PiperPython: Equatable, Sendable {
  let path: String
  /// "3.12".
  let version: String

  /// Those of the system, then those of `PATH`: a version manager's stand-in for a version it does
  /// not have comes after a Python that runs.
  ///
  /// Looked for by their full name, `python3.12`, which every distribution gives them: the version
  /// is known without running them, and one beside the system's default does too.
  static func all(
    environment: [String: String],
    isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
  ) -> [PiperPython] {
    let system = ["/usr/bin", "/usr/local/bin"]
    let user = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
      .filter { $0.hasPrefix("/") && !system.contains($0) }
    return (system + user).flatMap { folder in
      PiperRelease.pythons.map { PiperPython(path: folder + "/python" + $0, version: $0) }
    }
    .filter { isExecutable($0.path) }
  }

  /// Without the user's packages, variables and current folder (`-I`), nor the packages the
  /// distribution installed (`-S`): the standard library alone, and what `script` adds.
  static func arguments(script: String, _ arguments: [String]) -> [String] {
    ["-I", "-S", "-X", "utf8", "-c", script] + arguments
  }

  /// Fails unless it is the version its name says, with what unpacking needs.
  static let check = """
    import sys, zipfile, zlib
    sys.exit("%d.%d" % sys.version_info[:2] != sys.argv[1])
    """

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
