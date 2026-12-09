import Foundation

public enum TerminalEnvironment {
  // Inheriting the whole environment of a Finder-launched application leaks variables the user
  // never chose into every agent process, so the inherited part is an explicit allowlist.
  public static let inheritedKeys: Set<String> = Set<String>([
    "HOME",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "LOGNAME",
    "PATH",
    "SHELL",
    "SSH_AUTH_SOCK",
    "TMPDIR",
    "TZ",
    "USER",
  ]).union(platformKeys)

  /// What a shell needs on Windows and Linux on top of the Mac's (#501), as an agent does (#487):
  /// on Windows, PowerShell and node do not start without `SystemRoot`, and the user's folders are
  /// named by `USERPROFILE` and `APPDATA`; on Linux, the session's display and bus, which the
  /// clipboard and `xdg-open` reach.
  static var platformKeys: Set<String> {
    #if os(Windows)
      [
        "APPDATA", "COMPUTERNAME", "ComSpec", "HOMEDRIVE", "HOMEPATH", "LOCALAPPDATA",
        "NUMBER_OF_PROCESSORS", "OS", "PATHEXT", "PROCESSOR_ARCHITECTURE", "ProgramData",
        "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "CommonProgramFiles", "PSModulePath",
        "SystemDrive", "SystemRoot", "TEMP", "TMP", "USERDOMAIN", "USERNAME", "USERPROFILE",
        "windir",
      ]
    #elseif os(Linux)
      ["DBUS_SESSION_BUS_ADDRESS", "DISPLAY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR"]
    #else
      []
    #endif
  }

  #if os(Windows)
    public static let fallbackPath =
      #"C:\Windows\System32;C:\Windows;C:\Windows\System32\WindowsPowerShell\v1.0"#
  #else
    public static let fallbackPath = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  #endif

  // A terminal without these is a degraded terminal: programs fall back to monochrome output
  // and ASCII-only rendering. They describe the emulator drawing the output, so they are set
  // here rather than inherited: a Finder-launched application has no `TERM` at all, and one
  // launched from another terminal carries that terminal's.
  public static let capabilities: [String: String] = [
    "TERM": "xterm-256color",
    "COLORTERM": "truecolor",
    "TERM_PROGRAM": "VibeManager",
  ]

  public static func make(
    inheriting inherited: [String: String] = ProcessInfo.processInfo.environment,
    adding additions: [String: String] = [:]
  ) -> [String: String] {
    #if os(Windows)
      // Windows ignores the case of a variable's name: its `PATH` is written `Path`.
      let folded = Set(inheritedKeys.map { $0.uppercased() })
      var environment = inherited.filter { folded.contains($0.key.uppercased()) }
      let pathKey = environment.keys.first { $0.uppercased() == "PATH" } ?? "PATH"
    #else
      var environment = inherited.filter { inheritedKeys.contains($0.key) }
      let pathKey = "PATH"
    #endif

    environment.merge(capabilities) { _, capability in capability }
    environment = withLocale(environment)
    if environment[pathKey]?.isEmpty ?? true {
      environment[pathKey] = fallbackPath
    }

    for (key, value) in additions {
      #if os(Windows)
        for existing in environment.keys
        where existing != key && existing.caseInsensitiveCompare(key) == .orderedSame {
          environment[existing] = nil
        }
      #endif
      environment[key] = value
    }
    return environment
  }

  /// Gives a UTF-8 locale to an environment that names none. An application opened from the Finder
  /// inherits no `LANG`: left so, the shell and the agent run in the `C` locale, and `pbcopy`
  /// reads what they copy as Mac Roman — « été » lands on the clipboard as « √©t√© ».
  public static func withLocale(_ environment: [String: String]) -> [String: String] {
    let named = ["LANG", "LC_ALL", "LC_CTYPE"].contains { !(environment[$0] ?? "").isEmpty }
    guard !named else { return environment }
    var environment = environment
    environment["LANG"] = "en_US.UTF-8"
    return environment
  }
}
