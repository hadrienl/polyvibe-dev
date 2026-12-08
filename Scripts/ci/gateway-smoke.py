"""The gateway as a user meets it, on a real machine (#489): `vibe-gateway` started for real, and
the system's own `curl` in front of it.

    python3 Scripts/ci/gateway-smoke.py <path to vibe-gateway>

Behind the gateway, `stub-model-api.py` stands for a Responses endpoint on 127.0.0.1: no account,
no secret. It checks, and fails on the first that does not hold:

1. `curl` receives the Messages stream the gateway translates from the stub's Responses stream,
   as Claude Code would ask for it. The stub writes its stream at once: that each piece reaches
   the harness before the next is written is proven by `GatewayListenerTests`, not here;
2. a connection to the gateway's port by another address of this machine — the one another machine
   would reach it by — does not open: refused (curl exit code 7) on Linux. On Windows, whose
   firewall drops it, refused or timed out (28) while a listener on every interface answers by
   that same address; that listener is Python, and the firewall's rules go by program, so on
   Windows the proof is `GatewayListenerTests`, whose control runs in the same process. One to
   `::1` is refused;
3. the gateway killed, a new one listens on the same port at once, and serves.
"""

import importlib.util
import json
import os
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlunsplit

CURL = "curl.exe" if sys.platform == "win32" else "curl"
TURN = json.dumps({
    "model": "claude-sonnet",
    "max_tokens": 64,
    "stream": True,
    "messages": [{"role": "user", "content": "Say hello."}],
})


def fail(message):
    print(f"FAIL: {message}", flush=True)
    sys.exit(1)


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def outward_address():
    """This machine's address on its network: a UDP socket 'connected' sends nothing."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.connect(("192.0.2.1", 9))
        address = probe.getsockname()[0]
    if address.startswith("127.") or address == "0.0.0.0":
        fail(f"no address but the loopback ({address})")
    return address


def start_gateway(binary, endpoint, port):
    process = subprocess.Popen(
        [binary, "--base-url", endpoint, "--protocol", "responses", "--model", "stub-model",
         "--no-auth", "--port", str(port)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    line = process.stdout.readline().strip()
    if not line.startswith("ANTHROPIC_BASE_URL="):
        process.kill()
        fail(f"the gateway did not start on port {port}: {line!r} {process.stderr.read()!r}")
    fields = {key: value for key, value in (part.split("=", 1) for part in line.split())}
    return process, fields["ANTHROPIC_BASE_URL"], fields["ANTHROPIC_AUTH_TOKEN"]


def stream(base, token):
    """The turn through curl, its lines with the time each arrived."""
    started = time.monotonic()
    curl = subprocess.Popen(
        [CURL, "--silent", "--show-error", "--no-buffer", "--max-time", "60",
         "--include", "-X", "POST", f"{base}/v1/messages",
         "-H", "content-type: application/json", "-H", "anthropic-version: 2023-06-01",
         "-H", f"authorization: Bearer {token}", "--data-binary", "@-"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    curl.stdin.write(TURN.encode())
    curl.stdin.close()
    lines = []
    for raw in curl.stdout:
        lines.append((time.monotonic() - started, raw.decode("utf-8", "replace").rstrip("\r\n")))
    curl.wait()
    if curl.returncode != 0:
        fail(f"curl exited {curl.returncode}: {curl.stderr.read().decode()}")
    return lines


def check_stream(lines):
    text = "\n".join(line for _, line in lines)
    if not lines or " 200 " not in lines[0][1]:
        fail(f"no 200: {text[:500]}")
    if "content-type: text/event-stream" not in text.lower():
        fail(f"not an event stream: {text[:500]}")
    events = [line[len("event: "):] for _, line in lines if line.startswith("event: ")]
    for expected in ["message_start", "content_block_delta", "message_stop"]:
        if expected not in events:
            fail(f"no {expected} in {events}")
    if "Hello from the stub model." not in text:
        fail("the stub's text did not come through")
    print(f"stream: {len(events)} events, {events[0]} … {events[-1]}", flush=True)


def refused(url, control=None):
    """No connection at `url`. Linux resets one to a closed port: curl's 7. Windows' firewall drops
    it instead, which times out (28): that counts only if `control`, a listener on every interface
    reached by the same address, answers — otherwise the address itself would be unreachable."""
    result = subprocess.run(
        [CURL, "--silent", "--show-error", "--max-time", "15", "-X", "POST", url, "--data", "{}"],
        capture_output=True, text=True)
    allowed = {7, 28} if sys.platform == "win32" and control else {7}
    if result.returncode not in allowed:
        fail(f"{url}: curl exited {result.returncode}, not {sorted(allowed)}: {result.stderr.strip()}")
    if result.returncode == 28:
        answer = subprocess.run(
            [CURL, "--silent", "--max-time", "15", "-o", os.devnull, "-w", "%{http_code}", control],
            capture_output=True, text=True)
        if answer.stdout != "204":
            fail(f"{control} did not answer either ({answer.returncode}): the test proves nothing")
    print(f"refused ({result.returncode}): {url}", flush=True)


class Control(BaseHTTPRequestHandler):
    """Answers 204, on every interface."""

    def do_GET(self):
        self.send_response(204)
        self.end_headers()

    def log_message(self, format, *args):
        pass


def stop(process):
    process.kill()
    process.wait(timeout=30)


def main():
    binary = str(Path(sys.argv[1]).resolve())
    spec = importlib.util.spec_from_file_location(
        "stub_model_api", Path(__file__).resolve().parent / "stub-model-api.py")
    stub = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(stub)
    stub_port = free_port()
    server = ThreadingHTTPServer(("127.0.0.1", stub_port), stub.Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    # Plain HTTP on the loopback, as the gateway speaks to the agents: nothing leaves the machine.
    endpoint = urlunsplit(("http", f"127.0.0.1:{stub_port}", "/v1", "", ""))

    port = free_port()
    process, base, token = start_gateway(binary, endpoint, port)
    try:
        check_stream(stream(base, token))
        path = base.split(f":{port}", 1)[1]
        # Plain HTTP, as the gateway speaks: these connections must not open at all.
        outward = outward_address()
        control_server = ThreadingHTTPServer(("0.0.0.0", 0), Control)
        threading.Thread(target=control_server.serve_forever, daemon=True).start()
        control = urlunsplit(("http", f"{outward}:{control_server.server_address[1]}", "/", "", ""))
        refused(urlunsplit(("http", f"{outward}:{port}", f"{path}/v1/messages", "", "")), control)
        refused(urlunsplit(("http", f"[::1]:{port}", f"{path}/v1/messages", "", "")))
        control_server.shutdown()
    finally:
        stop(process)

    # At once: the port the gateway served on is free again.
    process, base, token = start_gateway(binary, endpoint, port)
    try:
        check_stream(stream(base, token))
        print(f"listened again on {port}", flush=True)
    finally:
        stop(process)
    print("OK", flush=True)


if __name__ == "__main__":
    main()
