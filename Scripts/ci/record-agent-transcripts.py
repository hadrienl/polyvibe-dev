#!/usr/bin/env python3
"""Records what the published Claude Code and Codex write on this machine, against a stub model
(#487). No session is signed in: these are stub-model recordings, not real sessions.

Runs the `claude` and `codex` that npm installed, each in a project folder whose name holds a space,
a dot and an accent, with their state folders (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`) in a temporary
folder and their model API pointed at `stub-model-api.py` on 127.0.0.1. No account, no secret: the
transcripts are written by the tools themselves, only the model's answers are the stub's.

Writes into <output>:
  claude/projects/<folder Claude Code chose>/<session>.jsonl
  codex/sessions/YYYY/MM/DD/rollout-….jsonl
  provenance.json   the platform, the tools' versions, the project's path and the folder names

    python3 Scripts/ci/record-agent-transcripts.py <output>
"""

import importlib.util
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone
from http.server import ThreadingHTTPServer
from pathlib import Path



def which(name):
    found = shutil.which(name)
    if not found:
        sys.exit(f"{name} is not installed")
    return found


def run(command, cwd, env, timeout=180):
    print("$", " ".join(command), flush=True)
    completed = subprocess.run(
        command, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True,
        text=True, encoding="utf-8", errors="replace", timeout=timeout,
    )
    print(completed.stdout[-2000:], flush=True)
    print(completed.stderr[-2000:], file=sys.stderr, flush=True)
    if completed.returncode != 0:
        sys.exit(f"{command[0]} exited with {completed.returncode}")
    return completed.stdout


def main():
    output = Path(sys.argv[1]).resolve()
    output.mkdir(parents=True, exist_ok=True)
    # The long path: Windows' temporary folder is often given in 8.3 form (`RUNNER~1`), which no
    # user's project is in and which Claude Code refuses to write to.
    root = Path(tempfile.mkdtemp(prefix="vibe-transcripts-")).resolve()
    project = root / "vibe project.é"
    project.mkdir()
    written = project / "hello.txt"
    os.environ["STUB_WRITE_FILE"] = str(written)
    # Loaded once STUB_WRITE_FILE is set, which it reads as it loads.
    spec = importlib.util.spec_from_file_location(
        "stub_model_api", Path(__file__).resolve().parent / "stub-model-api.py")
    stub = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(stub)

    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    server = ThreadingHTTPServer(("127.0.0.1", port), stub.Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{port}"

    claude_home = root / "claude-config"
    codex_home = root / "codex-home"
    codex_home.mkdir()
    env = dict(os.environ)
    for key in list(env):
        if key.upper().startswith(("ANTHROPIC_", "OPENAI_", "CLAUDE_", "CODEX_")):
            del env[key]
    env.update(
        CLAUDE_CONFIG_DIR=str(claude_home),
        ANTHROPIC_BASE_URL=base,
        ANTHROPIC_API_KEY="sk-ant-stub-not-a-key",
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
        DISABLE_AUTOUPDATER="1",
        CODEX_HOME=str(codex_home),
        STUB_API_KEY="stub-not-a-key",
    )

    claude = which("claude")
    codex = which("codex")
    claude_version = run([claude, "--version"], project, env).strip()
    codex_version = run([codex, "--version"], project, env).strip()

    run(
        [claude, "-p", "Write hello.txt", "--allowedTools", "Write", "--output-format", "text"],
        project, env)
    run(
        [
            codex, "exec", "--skip-git-repo-check",
            "-c", 'model_provider="stub"',
            "-c", 'model_providers.stub={name="stub", base_url="' + base
            + '/v1", env_key="STUB_API_KEY", wire_api="responses"}',
            "-m", "stub-model", "Say hi",
        ],
        project, env)
    time.sleep(1)

    claude_projects = claude_home / "projects"
    codex_sessions = codex_home / "sessions"
    shutil.copytree(claude_projects, output / "claude" / "projects", dirs_exist_ok=True)
    shutil.copytree(codex_sessions, output / "codex" / "sessions", dirs_exist_ok=True)
    provenance = {
        "recordedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "platform": platform.platform(),
        "system": platform.system(),
        "claudeCode": claude_version,
        "codex": codex_version,
        "projectPath": str(project),
        "writtenFile": str(written),
        "writtenFileExists": written.exists(),
        "claudeProjectFolders": sorted(p.name for p in claude_projects.iterdir()),
        "codexRollouts": sorted(str(p.relative_to(codex_sessions)) for p in codex_sessions.rglob("*.jsonl")),
        "model": "stub: Scripts/ci/stub-model-api.py",
        "runner": os.environ.get("RUNNER_NAME", ""),
        "run": os.environ.get("GITHUB_SERVER_URL", "") + "/" + os.environ.get("GITHUB_REPOSITORY", "")
        + "/actions/runs/" + os.environ.get("GITHUB_RUN_ID", ""),
    }
    (output / "provenance.json").write_text(json.dumps(provenance, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(json.dumps(provenance, indent=2, ensure_ascii=False))
    server.shutdown()


if __name__ == "__main__":
    main()
