// Stands in for Claude Code on Windows in the interface proof of the terminals (#504), built by
// terminals-windows.ps1: it shows a panel, and closes it on Escape. The console answers for the
// cursor on Windows: it is not asked here. A program, as Claude Code's own installer leaves, and
// not npm's claude.cmd: cmd.exe takes no argument of several lines, which a session opened again
// with its summary is given.
using System;

static class Claude {
  static int Main(string[] arguments) {
    string first = arguments.Length > 0 ? arguments[0] : "";
    if (first == "--version") {
      Console.WriteLine("2.1.288 (Claude Code)");
      return 0;
    }
    if (first == "auth") {
      Console.WriteLine("{\"loggedIn\": true}");
      return 0;
    }
    // A question of the aside (#921): on a fork of the conversation, out of any terminal.
    if (Array.IndexOf(arguments, "--fork-session") >= 0) {
      Console.In.ReadToEnd();
      Console.WriteLine("{\"type\": \"assistant\", \"message\": {\"content\": [{\"type\": \"text\", \"text\": \"**After the release.** The old version still reads the old column:\\n\\n- before it, a machine not updated yet would fail\\n- after it, going back stays possible\"}]}}");
      Console.WriteLine("{\"type\": \"result\", \"subtype\": \"success\", \"is_error\": false}");
      return 0;
    }
    if (Console.IsInputRedirected) return 0;
    Console.WriteLine("PROOF-AGENT answered");
    Console.WriteLine("Pick one");
    Console.WriteLine(" > 1. First");
    Console.WriteLine("   2. Second");
    Console.WriteLine(" Esc to cancel");
    while (true) {
      if (Console.ReadKey(true).Key != ConsoleKey.Escape) continue;
      Console.Clear();
      Console.WriteLine("PROOF-AGENT closed");
    }
  }
}
