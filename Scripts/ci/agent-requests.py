#!/usr/bin/env python3
"""Runs `RealAgentRequestTests` (#886): the published Claude Code and Codex, installed already, ask
their user for a permission, a question, the trust of a folder, against `stub-model-api.py`.

The tests of the package are built already. What the agents drew is kept in `requests`, at the root
of the repository.
"""

import importlib.util
import os
import subprocess
import sys
import tempfile
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TEST = [
    "swift", "test", "--package-path", str(ROOT / "Packages/VibeManagerKit"), "--skip-build",
    "--force-resolved-versions", "--build-system", "native", "--filter", "RealAgentRequestTests",
]


def main():
    record = ROOT / "requests"
    record.mkdir(exist_ok=True)
    # The long path: Windows' temporary folder is often given in 8.3 form (`RUNNER~1`).
    project = Path(tempfile.mkdtemp(prefix="vibe-requests-")).resolve() / "vibe project"
    os.environ["STUB_FOLDER"] = str(project)
    spec = importlib.util.spec_from_file_location(
        "stub_model_api", Path(__file__).with_name("stub-model-api.py"))
    stub = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(stub)
    server = ThreadingHTTPServer(("127.0.0.1", 0), stub.Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    environment = {
        key: value for key, value in os.environ.items()
        if not key.upper().startswith(("ANTHROPIC_", "OPENAI_", "CLAUDE_", "CODEX_"))
    }
    environment.update(
        VIBE_REAL_AGENT_MODEL=f"http://127.0.0.1:{server.server_address[1]}",
        VIBE_REAL_AGENT_FOLDER=str(project), VIBE_REAL_AGENT_RECORD=str(record))
    return subprocess.run(TEST, env=environment).returncode


if __name__ == "__main__":
    sys.exit(main())
