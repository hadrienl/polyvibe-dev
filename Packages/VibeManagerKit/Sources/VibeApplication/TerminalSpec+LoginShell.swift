import Foundation

#if canImport(Glibc)
  import Glibc
#endif

extension TerminalSpec {
  // The user's own login shell, so their prompt, aliases and version managers behave as they do
  // in their terminal. `-l` is what makes the shell read its login files, which is where most
  // developer tooling puts its PATH.
  public static func loginShell(
    workingDirectoryURL: URL,
    size: TerminalSize = .default,
    scrollback: TerminalScrollbackLimits = .default,
    role: TerminalRole = .agent
  ) -> TerminalSpec {
    let environment = TerminalEnvironment.make()
    #if os(Windows)
      let shell = DefaultShell.windows(environment: environment)
    #elseif os(Linux)
      let shell = DefaultShell.posix(environment: environment, accountShell: accountShell())
    #else
      let shellPath = environment["SHELL"].map { $0.isEmpty ? "/bin/zsh" : $0 } ?? "/bin/zsh"
      let shell = DefaultShell(path: shellPath, arguments: ["-l"])
    #endif
    return TerminalSpec(
      executableURL: URL(fileURLWithPath: shell.path),
      arguments: shell.arguments,
      environment: environment,
      workingDirectoryURL: workingDirectoryURL,
      initialSize: size,
      scrollback: scrollback,
      role: role
    )
  }

  #if os(Linux)
    /// The shell the account names, for a desktop session that does not set `SHELL` (#501).
    private static func accountShell() -> String? {
      guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
      return String(cString: shell)
    }
  #endif
}

/// The shell a terminal opens when it is asked for none: a side terminal's (#43), and the one the
/// terminal tests start (#501).
public struct DefaultShell: Hashable, Sendable {
  public let path: String
  public let arguments: [String]

  public init(path: String, arguments: [String]) {
    self.path = path
    self.arguments = arguments
  }

  /// Linux: `SHELL`, else the account's shell, else `/bin/sh`, as a login shell as on the Mac.
  public static func posix(environment: [String: String], accountShell: String?) -> DefaultShell {
    let named = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil }
    let account = accountShell.flatMap { $0.hasPrefix("/") ? $0 : nil }
    return DefaultShell(path: named ?? account ?? "/bin/sh", arguments: ["-l"])
  }

  /// Windows: PowerShell 7 (`pwsh.exe`) where `Path` finds it, else Windows PowerShell, which every
  /// Windows since 7 has, else `cmd.exe`. Windows has no login shell: a PowerShell reads its
  /// profile in any case, and is only asked not to print its banner, and to keep its process's
  /// folder where it is (`powerShellArguments`).
  public static func windows(
    environment: [String: String],
    isFile: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> DefaultShell {
    let path = value(of: "PATH", in: environment) ?? ""
    for directory in path.split(separator: ";") where !directory.isEmpty {
      let candidate = joined(String(directory), "pwsh.exe")
      if isFile(candidate) { return DefaultShell(path: candidate, arguments: powerShellArguments) }
    }
    let root = value(of: "SystemRoot", in: environment) ?? #"C:\Windows"#
    let powerShell = joined(root, #"System32\WindowsPowerShell\v1.0\powershell.exe"#)
    if isFile(powerShell) { return DefaultShell(path: powerShell, arguments: powerShellArguments) }
    let commandShell = value(of: "ComSpec", in: environment) ?? joined(root, #"System32\cmd.exe"#)
    return DefaultShell(path: commandShell, arguments: [])
  }

  /// PowerShell's `cd` moves its own location, not its process's folder, which is what a side
  /// terminal's inspector reads (#504), as the Mac reads a shell's from the kernel: at each prompt,
  /// after its profile's, the process's folder follows the location, when it is one of the file
  /// system. The prompt the profile set is drawn first, so that it still reads the last command's
  /// `$?`, and its text is returned as it was; a language mode other than the full one (Constrained
  /// Language) leaves the folder where it was, without an error. Plain text, one line and no double
  /// quote: `-EncodedCommand` would spare the quoting, but is what security tools watch for.
  public static let powerShellPromptHook =
    "$__polyvibePrompt = $function:prompt; function global:prompt { "
    + "$__polyvibeLine = & $__polyvibePrompt; "
    + "if ($ExecutionContext.SessionState.LanguageMode -eq 'FullLanguage' "
    + "-and $PWD.Provider.Name -eq 'FileSystem') { "
    + "try { [System.IO.Directory]::SetCurrentDirectory($PWD.ProviderPath) } "
    + "catch { $global:Error.RemoveAt(0) } }; "
    + "$__polyvibeLine }"

  public static var powerShellArguments: [String] {
    ["-NoLogo", "-NoExit", "-Command", powerShellPromptHook]
  }

  /// A variable of the environment. Windows ignores the case of their names: `Path` is `PATH`.
  private static func value(of name: String, in environment: [String: String]) -> String? {
    let found = environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    return found.flatMap { $0.isEmpty ? nil : $0 }
  }

  private static func joined(_ directory: String, _ name: String) -> String {
    directory.hasSuffix(#"\"#) || directory.hasSuffix("/")
      ? directory + name : directory + #"\"# + name
  }
}
