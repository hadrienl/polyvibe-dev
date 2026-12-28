// Lab #905: codex.exe, which hands everything to fake_codex.py beside it, in the same console.
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
static class Codex {
  static int Main(string[] arguments) {
    string folder = AppDomain.CurrentDomain.BaseDirectory;
    if (arguments.Length == 1 && arguments[0] == "--version") { Console.WriteLine("codex-cli 0.180.0"); return 0; }
    string list = Path.Combine(Path.GetTempPath(), "codex-" + Guid.NewGuid() + ".args");
    File.WriteAllText(list, string.Join("\0", arguments), new UTF8Encoding(false));
    var start = new ProcessStartInfo(Environment.GetEnvironmentVariable("LAB_PYTHON") ?? File.ReadAllText(Path.Combine(folder, "python.txt")).Trim(),
      "\"" + Path.Combine(folder, "fake_codex.py") + "\" \"" + list + "\"") { UseShellExecute = false };
    using (var child = Process.Start(start)) { child.WaitForExit(); return child.ExitCode; }
  }
}
