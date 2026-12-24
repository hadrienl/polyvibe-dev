import Foundation
import VibeApplication
import VibeBrowser
import VibeTerminal

/// The commands put in front of an agent's `PATH` (#507), as the Mac's composition puts them:
/// `vibe`, which drives its session's web view, and on Linux `xdg-open`, which sends a web page to
/// that web view rather than to a browser.
///
/// Windows opens pages with `start`, a word of `cmd.exe` and not a program: nothing takes its place.
struct AgentCommands {
  let directory: URL
  /// What the agent's environment needs for them.
  let environment: [String: String]

  /// Written again at each launch, so that they follow the application when it moves.
  static func install(
    at location: TerminalHostLocation, executable: String, diagnostics: Diagnostics
  ) -> AgentCommands? {
    guard (try? location.prepare()) != nil else { return nil }
    let directory = location.directory.appendingPathComponent("bin", isDirectory: true)
    let commands = AgentCommands(directory: directory, executable: executable)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for (name, script) in scripts(for: executable) {
        let command = directory.appendingPathComponent(name, isDirectory: false)
        do {
          try Data(script.utf8).write(to: command, options: .atomic)
        } catch let error where FileReplacement.isHeld(error) {
          // The application is starting, on its main thread: written a moment later (#855).
          Task.detached {
            do {
              try FileReplacement.write(Data(script.utf8), to: command)
            } catch {
              let code = DiagnosticValue.win32Code(of: error) ?? .code(0)
              diagnostics.record(.lifecycle, .error, "app.agentCommandNotWritten", ["win32": code])
            }
          }
        }
        #if !os(Windows)
          try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: command.path)
        #endif
      }
      return commands
    } catch {
      return nil
    }
  }

  /// The folder as `PATH` names it.
  var path: String {
    #if os(Windows)
      directory.path.replacingOccurrences(of: "/", with: "\\")
    #else
      directory.path
    #endif
  }

  #if os(Windows)
    /// Names this executable to the commands: a batch file is read in the console's code page, and
    /// could not name every folder.
    private static let executableKey = "VIBE_BROWSER_COMMAND"

    private init(directory: URL, executable: String) {
      self.directory = directory
      environment = [Self.executableKey: executable]
    }

    /// One for `cmd.exe`, one for PowerShell, one for Git's shell, which Claude Code runs.
    ///
    /// PowerShell takes its own before the batch file, to which it hands an address without quotes:
    /// `cmd.exe` would end it at the first `&` and run what follows. Piped, so that PowerShell waits
    /// for the answer of a program that has a window.
    private static func scripts(for executable: String) -> [String: String] {
      let flag = BrowserBridge.commandLineFlag
      return [
        "vibe.cmd": "@\"%\(executableKey)%\" \(flag) %*\r\n",
        "vibe.ps1":
          "& $env:\(executableKey) \(flag) @args | Write-Output\r\nexit $LASTEXITCODE\r\n",
        "vibe": "#!/bin/sh\nexec \"$\(executableKey)\" \(flag) \"$@\"\n",
      ]
    }
  #else
    private init(directory: URL, executable: String) {
      self.directory = directory
      environment = [
        "BROWSER": directory.appendingPathComponent("xdg-open", isDirectory: false).path
      ]
    }

    private static func scripts(for executable: String) -> [String: String] {
      let quoted = "'" + executable.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
      let flag = BrowserBridge.commandLineFlag
      // Opens outside: the agent's own `xdg-open`, which it could run itself; only its web
      // addresses are kept for the session's web view.
      let systemOpen = "/usr/bin/xdg-open"
      return [
        "vibe": "#!/bin/sh\nexec \(quoted) \(flag) \"$@\"\n",
        "xdg-open": """
        #!/bin/sh
        # A web page opened from a Polyvibe session goes to the session's web view.
        if [ "$#" -eq 1 ]; then
          case "$1" in
            http://*|https://*)
              \(quoted) \(flag) browser open "$1" >/dev/null 2>&1 && exit 0
              ;;
          esac
        fi
        # The system's own runs $BROWSER where there is no desktop: it would come back here.
        unset BROWSER
        exec \(systemOpen) "$@"

        """,
      ]
    }
  #endif
}
