import Foundation
import VibeAgentTools
import VibeAgents
import VibeBrowser
import VibeProcess
import VibeTerminal

// Two things in one program, for the tests of #505 on Windows and Linux:
//
// - what the application's binary is to an agent: its activity hook (`--agent-hook`) and the bridge
//   to its tools (`--browser-bridge`), except that any process of the same user is taken for the
//   application, the test binary being another file;
// - a stand-in for Claude Code or Codex (`--stand-in <agent> <folder>`), which does with what it is
//   handed what the published CLIs do: it runs the hooks of its options as they say, shows its
//   prompt, takes what is typed there, and calls the tools of the server it was given. It answers
//   nobody and reaches no network. What it was started with and what it was told are written in
//   its folder.
let arguments = CommandLine.arguments
AgentActivityHookProgram.runIfRequested()
if arguments.count >= 3, arguments[1] == BrowserBridge.bridgeFlag {
  guard let server = BrowserBridge.server(in: Array(arguments.dropFirst(3))) else { exit(64) }
  BrowserBridge.runBridge(
    socketPath: arguments[2], server: server, verifier: SameUserPeerVerifier())
  exit(0)
}
guard arguments.count >= 4, arguments[1] == "--stand-in" else { exit(64) }
StandInAgent(
  isCodex: arguments[2] == "codex", folder: URL(fileURLWithPath: arguments[3], isDirectory: true),
  arguments: Array(arguments.dropFirst(4))
).run()
