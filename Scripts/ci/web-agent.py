"""A stand-in for Claude Code, for the proof of the web view's tools (#507): started by Polyvibe in
a session, it calls each tool of `vibe-browser` through the bridge its options name, as the CLI
does, and writes what they answer in its folder. It answers nobody and reaches no network.

Usage: web-agent.py <folder> <pages' address> <address of another site> <Claude Code's options>
"""

import base64
import json
import os
import subprocess
import sys
import time

folder, pages, away, options = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
if options[:1] == ["--version"]:
    print("2.1.337 (Claude Code)")
    sys.exit(0)
if options[:1] == ["auth"]:
    print('{"loggedIn": true, "authMethod": "claude.ai", "email": "someone@example.com"}')
    sys.exit(0)
if options[:1] == ["-p"]:
    sys.exit(0)


def named(name):
    return os.path.join(folder, name)


def server():
    """The command of `vibe-browser` in the `--mcp-config` options."""
    for index, option in enumerate(options[:-1]):
        if option != "--mcp-config":
            continue
        value = options[index + 1]
        if not value.startswith("{"):
            with open(value, encoding="utf-8") as file:
                value = file.read()
        found = json.loads(value)["mcpServers"].get("vibe-browser")
        if found:
            return [found["command"], *found["args"]]
    sys.exit("No vibe-browser server in the options.")


class Tools:
    """The bridge, spoken to as an MCP client does: a JSON message a line."""

    def __init__(self):
        self.process = subprocess.Popen(
            server(), stdin=subprocess.PIPE, stdout=subprocess.PIPE, encoding="utf-8"
        )
        self.count = 0
        self.ask("initialize", {"protocolVersion": "2025-06-18"})
        self.names = [tool["name"] for tool in self.ask("tools/list", {})["tools"]]

    def ask(self, method, parameters):
        self.count += 1
        message = {"jsonrpc": "2.0", "id": self.count, "method": method, "params": parameters}
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        while True:
            line = self.process.stdout.readline()
            if not line:
                raise RuntimeError(f"The bridge ended before it answered {method}.")
            answer = json.loads(line)
            if answer.get("id") == self.count:
                return answer.get("result") or answer

    def call(self, step, tool, picture=None, **arguments):
        """Calls a tool, and keeps under `step` what it says."""
        started = time.monotonic()
        result = self.ask("tools/call", {"name": tool, "arguments": arguments})
        text = "\n".join(part["text"] for part in result.get("content", []) if "text" in part)
        images = [part for part in result.get("content", []) if part["type"] == "image"]
        if images and picture:
            with open(named(picture), "wb") as file:
                file.write(base64.b64decode(images[0]["data"]))
        steps.append(
            {
                "step": step,
                "tool": tool,
                "isError": bool(result.get("isError", "error" in result)),
                "text": text,
                "images": len(images),
                "seconds": round(time.monotonic() - started, 2),
            }
        )
        keep()
        return text


steps = []
tools = None


def keep():
    with open(named("answers.json"), "w", encoding="utf-8") as file:
        json.dump(
            {"tools": tools.names if tools else [], "steps": steps}, file, ensure_ascii=False, indent=2
        )


def mark(name):
    open(named(name), "w").close()


def wait(name):
    while not os.path.exists(named(name)):
        time.sleep(0.1)


def command(step, *arguments):
    """A command of the agent's shell, found on the `PATH` Polyvibe gave it."""
    shell = os.name == "nt"
    done = subprocess.run(
        subprocess.list2cmdline(arguments) if shell else arguments,
        shell=shell, capture_output=True, encoding="utf-8", timeout=60,
    )
    steps.append(
        {"step": step, "status": done.returncode, "text": done.stdout, "errors": done.stderr}
    )
    keep()


def out_of_sight():
    opened = json.loads(tools.call("open", "tab_open", url=f"{pages}/agent"))
    first = opened.get("id")
    tools.call("read", "page_read")
    tools.call("read text", "page_read", mode="text")
    tools.call("fill", "page_fill", selector="#task", value="Ship")
    tools.call("fill secret", "page_fill", selector="#secret", value="hunter2")
    snapshot = tools.call("read again", "page_read")
    save = next(line for line in snapshot.splitlines() if "button “Save”" in line)
    tools.call("click", "page_click", ref=save.strip().lstrip("[").split("]")[0])
    # A dialog nobody sees must not hold the tool.
    tools.call("dialog", "page_click", selector="#delete")
    tools.call("size", "page_evaluate", script="[innerWidth, document.getElementById('delete').textContent]")
    tools.call("stale", "page_click", ref="e999")
    tools.call("evaluate", "page_evaluate", script="document.getElementById('count').textContent")
    tools.call("evaluate values", "page_evaluate", script="[1, 0, true, null, 'é']")
    tools.call(
        "evaluate body", "page_evaluate",
        script="await new Promise(r => setTimeout(r, 10)); return {n: 2}",
    )
    tools.call("evaluate error", "page_evaluate", script="throw new Error('on purpose')")
    tools.call("console", "page_console")
    tools.call("console errors", "page_console", level="error")
    tools.call("picture", "page_screenshot", picture="hidden.png")
    tools.call("click link", "page_click", selector="#new")
    windows = json.loads(tools.call("windows", "tabs_list"))
    for tab in windows:
        if tab["id"] != first:
            tools.call("close window", "tab_close", tab=tab["id"])
    second = json.loads(
        tools.call("open behind", "tab_open", url=f"{pages}/two", activate=False)
    ).get("id")
    tools.call("list", "tabs_list")
    tools.call("activate", "tab_activate", tab=second)
    tools.call("navigate", "tab_navigate", tab=second, url=f"{pages}/one")
    tools.call("reload", "tab_reload", tab=second, ignoreCache=True)
    tools.call("close", "tab_close", tab=second)
    tools.call("activate first", "tab_activate", tab=first)
    page = named("page.html")
    with open(page, "w", encoding="utf-8") as file:
        file.write("<!doctype html><meta charset=utf-8><title>File page</title><p>Héllo</p>")
    own = json.loads(tools.call("open file", "tab_open", url=page)).get("id")
    tools.call("read file", "page_read", mode="text")
    tools.call("close file", "tab_close", tab=own)
    tools.call("refused address", "tab_open", url="javascript:alert(1)")
    # Not a port browsers never open, such as 9: that one fails without a connection.
    tools.call("nobody listens", "tab_open", url="http://127.0.0.1:8599/")
    command("vibe", "vibe", "browser", "list")
    if os.name != "nt":
        command("xdg-open", "xdg-open", f"{pages}/one")


def on_screen():
    tools.call("open away", "tab_open", url=f"{away}/agent")
    # Asked once: allowed for the session.
    tools.call("read away", "page_read", mode="text")
    tools.call("console away", "page_console")
    # Asked and refused, then asked and always allowed.
    tools.call("click refused", "page_click", selector="#save")
    tools.call("fill allowed", "page_fill", selector="#task", value="Away")
    tools.call("click allowed", "page_click", selector="#save")
    tools.call("picture away", "page_screenshot", picture="shown.png")
    # Behind the tab in front, in a window that is on screen.
    first = json.loads(steps[0]["text"])["id"]
    tools.call("picture behind", "page_screenshot", picture="behind.png", tab=first)
    if os.name == "nt":
        command(
            "powershell", "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
            f"vibe browser open '{pages}/two?a=1&echo.b=2'",
        )


mark("started")
try:
    wait("hidden")
    tools = Tools()
    out_of_sight()
    mark("hidden-done")
    wait("shown")
    on_screen()
except Exception as error:  # Said in the report, whatever it is.
    steps.append({"step": "ended early", "isError": True, "text": repr(error)})
    keep()
mark("hidden-done")
mark("shown-done")
while sys.stdin.read(1):
    pass  # Nobody is answered: the session stays open until it is closed.
