#!/usr/bin/env python3
"""Checks, on the published Claude Code and Codex, the forms Polyvibe gives their options on Windows
(#505), against a stub model on 127.0.0.1: no account, no secret.

- Claude Code runs a hook given as a program and its arguments (`args`), without a shell, from a
  settings file, and reads its instructions from a file.
- Codex runs `cmd.exe /d /s /c "call %VIBE_AGENT_HOOK% codex Stop"`, whichever shell it goes
  through, from a folder whose name holds an `&`.
  Elsewhere than on Windows its hooks are scripts, proven by VibeAgentsTests: skipped.

A Python script stands for the application's hook program: what is checked is that the CLI starts it
with its arguments, its input and `VIBE_AGENT_ACTIVITY_LOG`. The forms themselves are pinned by
`AgentActivityHookProgramTests`.

    python3 Scripts/ci/check-agent-hooks.py
"""

import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import ThreadingHTTPServer
from pathlib import Path

RECORDER = """
import json, os, sys
data = sys.stdin.buffer.read()
with open(os.environ["VIBE_AGENT_ACTIVITY_LOG"], "a", encoding="utf-8") as log:
    log.write(json.dumps({"arguments": sys.argv[1:], "input": json.loads(data or b"{}")}) + "\\n")
"""
MARKER = "The word of the day is chrysanthemum."


def run(command, cwd, env):
    completed = subprocess.run(
        command, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True,
        encoding="utf-8", errors="replace", timeout=180)
    print("$", command[0], completed.returncode, completed.stdout[-1500:], completed.stderr[-1500:], flush=True)
    if completed.returncode != 0:
        sys.exit(f"{command[0]} exited with {completed.returncode}")


def expect(log, agent, events):
    lines = [json.loads(line) for line in log.read_text("utf-8").splitlines()] if log.exists() else []
    print(agent, [line["arguments"] for line in lines], flush=True)
    for event in events:
        found = [line for line in lines if line["arguments"] == ["--agent-hook", agent, event]]
        if not found or found[0]["input"].get("hook_event_name") != event:
            sys.exit(f"{agent}: the hook of {event} did not run as asked")


def stays_open(command, cwd, env):
    """Whether the CLI, in a terminal, takes its options rather than refuse them and exit."""
    import pty

    pid, terminal = pty.fork()
    if pid == 0:
        os.chdir(cwd)
        os.execvpe(command[0], command, env)
    output = b""

    def read():
        nonlocal output
        try:
            while chunk := os.read(terminal, 4096):
                output += chunk
        except OSError:
            pass

    threading.Thread(target=read, daemon=True).start()
    ended = 0
    for _ in range(20):
        time.sleep(0.5)
        ended, _ = os.waitpid(pid, os.WNOHANG)
        if ended:
            break
    if not ended:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
    print(output[-600:], flush=True)
    return not ended and len(output) > 0


def main():
    root = Path(tempfile.mkdtemp(prefix="vibe-hooks-")).resolve()
    # A space, as in `C:\\Program Files`.
    tools = root / "Program Files"
    project = root / "project"
    codex_home = root / "codex-home"
    for folder in (tools, project, codex_home):
        folder.mkdir()
    recorder = tools / "recorder.py"
    recorder.write_text(RECORDER, "utf-8")

    os.environ["STUB_WRITE_FILE"] = str(project / "hello.txt")
    spec = importlib.util.spec_from_file_location(
        "stub_model_api", Path(__file__).resolve().parent / "stub-model-api.py")
    stub = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(stub)
    bodies = []

    class Handler(stub.Handler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            bodies.append(body)
            connection, self.rfile = self.rfile, io.BytesIO(body)
            try:
                super().do_POST()
            finally:
                self.rfile = connection

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"

    env = {
        key: value for key, value in os.environ.items()
        if not key.upper().startswith(("ANTHROPIC_", "OPENAI_", "CLAUDE_", "CODEX_"))
    }
    env.update(
        CLAUDE_CONFIG_DIR=str(root / "claude-config"), ANTHROPIC_BASE_URL=base,
        ANTHROPIC_API_KEY="sk-ant-stub-not-a-key", CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
        DISABLE_AUTOUPDATER="1", CODEX_HOME=str(codex_home), STUB_API_KEY="stub-not-a-key",
        VIBE_AGENT_HOOK='"%VIBE_AGENT_HOOK_PATH%" --agent-hook')
    if sys.platform == "win32":
        # The application, by one path: a batch file that starts the recorder, in a folder whose
        # name `cmd.exe` would cut at its `&` outside quotes.
        program = root / "R&D tools" / "hook.cmd"
        program.parent.mkdir()
        program.write_text(f'@"{sys.executable}" "{recorder}" %*\r\n', "utf-8", newline="")
        env["VIBE_AGENT_HOOK_PATH"] = str(program)

    events = ["SessionStart", "UserPromptSubmit", "Stop"]
    settings = root / "settings.json"
    settings.write_text(json.dumps({"hooks": {
        event: [{"hooks": [{
            "type": "command", "timeout": 10, "command": sys.executable,
            "args": [str(recorder), "--agent-hook", "claude", event],
        }]}] for event in events
    }}), "utf-8")
    instructions = root / "instructions.md"
    instructions.write_text(f"Two paragraphs.\n\n{MARKER}\n", "utf-8")
    log = root / "claude.log"
    claude = [
        shutil.which("claude"), "--settings", str(settings),
        "--append-system-prompt-file", str(instructions),
    ]
    run(claude + ["-p", "Say hi"], project, dict(env, VIBE_AGENT_ACTIVITY_LOG=str(log)))
    expect(log, "claude", events)
    if not any(MARKER.encode() in body for body in bodies):
        sys.exit("claude: the instructions of the file did not reach the model")
    if sys.platform == "win32":
        # A doubled quote is the only form of one that crosses `cmd.exe` (`BatchFileCommandLine`).
        # The C runtime reads it as one quote, `CommandLineToArgvW` does not: `claude.exe` must.
        bodies.clear()
        line = f'cmd.exe /e:ON /v:OFF /d /c ""{shutil.which("claude")}" -p "say ""one two"" three""'
        subprocess.run(line, cwd=project, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=180)
        whole = any(b'say \\"one two\\" three' in body for body in bodies)
        if not whole:
            sys.exit("claude: an argument holding quotes did not cross claude.cmd whole")
    if sys.platform != "win32":
        terminal = dict(env, TERM="xterm-256color", VIBE_AGENT_ACTIVITY_LOG=str(root / "tty.log"))
        if not stays_open(claude, project, terminal):
            sys.exit("claude: it refuses its options in a terminal")
        print("Codex's hooks are scripts here: nothing to check.")
        return

    # Past npm's `codex.cmd`, where Python would leave the `%` for cmd.exe to expand. Polyvibe
    # escapes them (`BatchFileCommandLine`).
    script = Path(shutil.which("codex")).parent / "node_modules/@openai/codex/bin/codex.js"
    log = root / "codex.log"
    options = []
    for event in events:
        command = f'cmd.exe /d /s /c "call %VIBE_AGENT_HOOK% codex {event}"'
        options += [
            "-c", f'hooks.{event}=[{{hooks=[{{type="command",timeout=10,command={json.dumps(command)}}}]}}]']
    run(
        [
            shutil.which("node"), str(script), "exec", "--skip-git-repo-check",
            "--dangerously-bypass-hook-trust", *options, "-c", 'model_provider="stub"',
            "-c", f'model_providers.stub={{name="stub", base_url="{base}/v1", env_key="STUB_API_KEY", wire_api="responses"}}',
            "-m", "stub-model", "Say hi",
        ],
        project, dict(env, VIBE_AGENT_ACTIVITY_LOG=str(log)))
    expect(log, "codex", events)


if __name__ == "__main__":
    main()
