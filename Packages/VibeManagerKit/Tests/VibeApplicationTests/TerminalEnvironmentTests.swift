import Testing
import VibeApplication

@Test("The environment is built from an allowlist")
func environmentUsesAnAllowlist() {
  let environment = TerminalEnvironment.make(
    inheriting: [
      "HOME": "/Users/test",
      "PATH": "/usr/bin",
      "AWS_SECRET_ACCESS_KEY": "secret",
      "ANTHROPIC_API_KEY": "secret",
      "XPC_SERVICE_NAME": "com.apple.xpc",
    ]
  )

  #expect(environment["HOME"] == "/Users/test")
  #expect(environment["PATH"] == "/usr/bin")
  #expect(environment["AWS_SECRET_ACCESS_KEY"] == nil)
  #expect(environment["ANTHROPIC_API_KEY"] == nil)
  #expect(environment["XPC_SERVICE_NAME"] == nil)
}

@Test("The terminal announces colour support and a locale")
func environmentDeclaresTerminalCapabilities() {
  let environment = TerminalEnvironment.make(inheriting: [:])

  #expect(environment["TERM"] == "xterm-256color")
  #expect(environment["COLORTERM"] == "truecolor")
  #expect(environment["TERM_PROGRAM"] == "VibeManager")
  #expect(environment["LANG"] == "en_US.UTF-8")
  #expect(environment["PATH"] == TerminalEnvironment.fallbackPath)
}

@Test("An inherited locale is preserved")
func environmentPreservesInheritedLocale() {
  let environment = TerminalEnvironment.make(inheriting: ["LANG": "fr_FR.UTF-8"])

  #expect(environment["LANG"] == "fr_FR.UTF-8")
}

@Test("An empty locale counts as none, a character type alone as one")
func environmentLocaleFallback() {
  #expect(TerminalEnvironment.withLocale(["LANG": ""])["LANG"] == "en_US.UTF-8")
  let characterType = TerminalEnvironment.withLocale(["LC_CTYPE": "fr_FR.UTF-8"])
  #expect(characterType["LANG"] == nil)
  #expect(characterType["LC_CTYPE"] == "fr_FR.UTF-8")
}

@Test("Additions override the inherited environment")
func environmentAdditionsWin() {
  let environment = TerminalEnvironment.make(
    inheriting: ["PATH": "/usr/bin"],
    adding: ["PATH": "/opt/homebrew/bin:/usr/bin", "VIBE_SESSION": "1"]
  )

  #expect(environment["PATH"] == "/opt/homebrew/bin:/usr/bin")
  #expect(environment["VIBE_SESSION"] == "1")
}

@Test("Linux's default shell is SHELL, else the account's, else /bin/sh, as a login shell (#501)")
func posixDefaultShell() {
  #expect(
    DefaultShell.posix(environment: ["SHELL": "/usr/bin/fish"], accountShell: "/bin/bash")
      == DefaultShell(path: "/usr/bin/fish", arguments: ["-l"]))
  #expect(
    DefaultShell.posix(environment: [:], accountShell: "/bin/bash")
      == DefaultShell(path: "/bin/bash", arguments: ["-l"]))
  #expect(
    DefaultShell.posix(environment: ["SHELL": ""], accountShell: nil)
      == DefaultShell(path: "/bin/sh", arguments: ["-l"]))
}

@Test("Windows' default shell is pwsh where Path finds it, else PowerShell, else cmd (#501)")
func windowsDefaultShell() {
  let environment = [
    "Path": #"C:\Windows\System32;C:\Program Files\PowerShell\7\"#, "SystemRoot": #"C:\Windows"#,
    "ComSpec": #"C:\Windows\System32\cmd.exe"#,
  ]
  let pwsh = #"C:\Program Files\PowerShell\7\pwsh.exe"#
  let powerShell = #"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#

  #expect(
    DefaultShell.windows(environment: environment) { [pwsh, powerShell].contains($0) }
      == DefaultShell(path: pwsh, arguments: DefaultShell.powerShellArguments))
  #expect(
    DefaultShell.windows(environment: environment) { $0 == powerShell }
      == DefaultShell(path: powerShell, arguments: DefaultShell.powerShellArguments))
  #expect(
    DefaultShell.windows(environment: environment) { _ in false }
      == DefaultShell(path: #"C:\Windows\System32\cmd.exe"#, arguments: []))
  #expect(
    DefaultShell.windows(environment: [:]) { _ in false }
      == DefaultShell(path: #"C:\Windows\System32\cmd.exe"#, arguments: []))
}

@Test("PowerShell is started with its prompt hook, on one line and without a double quote (#504)")
func powerShellPromptHook() {
  #expect(
    DefaultShell.powerShellArguments
      == ["-NoLogo", "-NoExit", "-Command", DefaultShell.powerShellPromptHook])
  let hook = DefaultShell.powerShellPromptHook
  #expect(!hook.contains("\"") && !hook.contains("\n"))
  // The user's prompt is drawn before anything else runs, so that it reads their command's `$?`.
  let drawn = hook.range(of: "& $__polyvibePrompt")?.lowerBound
  let moved = hook.range(of: "SetCurrentDirectory")?.lowerBound
  #expect(drawn != nil && moved != nil && drawn.map { $0 < moved! } == true)
}
