#!/usr/bin/env python3
"""Runs `RealAgentRequestTests` (#886): the published Claude Code and Codex, installed already, ask
their user for a permission, a question, the trust of a folder, against `stub-model-api.py`.

    python3 Scripts/ci/agent-requests.py <folder for the records> <command that runs the tests> …
"""

import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def main():
    record = Path(sys.argv[1]).resolve()
    record.mkdir(parents=True, exist_ok=True)
    # The long path: Windows' temporary folder is often given in 8.3 form (`RUNNER~1`).
    root = Path(tempfile.mkdtemp(prefix="vibe-requests-")).resolve()
    project = root / "vibe project"
    address = root / "address"
    with open(record / "model.log", "w", encoding="utf-8") as log:
        model = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve().parent / "stub-model-api.py"), str(address)],
            env=dict(os.environ, STUB_FOLDER=str(project)), stderr=log)
        try:
            for _ in range(100):
                if address.exists():
                    break
                time.sleep(0.1)
            else:
                sys.exit("the stand-in of the model did not start")
            environment = {
                key: value for key, value in os.environ.items()
                if not key.upper().startswith(("ANTHROPIC_", "OPENAI_", "CLAUDE_", "CODEX_"))
            }
            environment.update(
                VIBE_REAL_AGENT_MODEL=address.read_text("ascii"),
                VIBE_REAL_AGENT_FOLDER=str(project), VIBE_REAL_AGENT_RECORD=str(record))
            sys.exit(subprocess.run(sys.argv[2:], env=environment).returncode)
        finally:
            model.kill()


if __name__ == "__main__":
    main()
