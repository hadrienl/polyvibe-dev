"""A stand-in for the model APIs of Claude Code and Codex, on 127.0.0.1 (#487).

The CI runs the published `claude` and `codex` that npm installs, on GitHub's Windows and Linux
runners, against this server instead of Anthropic's and OpenAI's: no account, no secret, no signed
in session. What the tools write around the answers is theirs; the answers are this stub's, so a
transcript recorded this way is a stub-model recording, not a real session. It answers:

- Anthropic's Messages API, `POST /v1/messages`, streamed (SSE) or not, with one text block. With
  `STUB_WRITE_FILE` set to an absolute path, a request that offers the `Write` tool and holds no
  tool result yet is answered with a call to it, writing that file: the transcript then names a
  file the way the platform writes paths;
- OpenAI's Responses API, `POST /v1/responses`, streamed, with one assistant message;
- anything else with an empty JSON object, so that an optional call does not stop the tool.

Nothing of a request is sent back in an answer, not even the model's name. Every request is logged
on the standard error, its path and size only.

The requests an agent makes of its user (#886) are asked for by the words of a message, `stub-asks
<what>`, `what` being one of `ASKS`: the answer is then a call to the tool that has the CLI draw its
own dialog — a command to allow, a script of many lines, a file to write, a question — with what
this file holds, never anything of the request; a file is written in `STUB_FOLDER`. Once the tool
has a result, the answer is the text again.

It is a module: `record-agent-transcripts.py` and `agent-requests.py` serve its `Handler` on
127.0.0.1, on a free port.
"""

import json
import os
import sys
import uuid
from http.server import BaseHTTPRequestHandler

ANSWER = "Hello from the stub model."


def sse(events):
    return "".join(
        f"event: {name}\ndata: {json.dumps(data)}\n\n" for name, data in events
    ).encode()


WRITE_FILE = os.environ.get("STUB_WRITE_FILE")


def wants_tool(request):
    """Whether to answer with a call to `Write`: offered, and not answered yet."""
    if not WRITE_FILE or not isinstance(request, dict):
        return False
    if not any(isinstance(t, dict) and t.get("name") == "Write" for t in request.get("tools") or []):
        return False
    for message in request.get("messages") or []:
        content = message.get("content") if isinstance(message, dict) else None
        if isinstance(content, list) and any(
            isinstance(block, dict) and block.get("type") == "tool_result" for block in content
        ):
            return False
    return True


def tool_message(model, call):
    name, arguments = call
    return {
        "id": "msg_stub_" + uuid.uuid4().hex[:20],
        "type": "message",
        "role": "assistant",
        "model": model,
        "content": [
            {
                "type": "tool_use",
                "id": "toolu_stub_" + uuid.uuid4().hex[:20],
                "name": name,
                "input": arguments,
            }
        ],
        "stop_reason": "tool_use",
        "stop_sequence": None,
        "usage": {"input_tokens": 12, "output_tokens": 9},
    }


def tool_stream(model, call):
    message = tool_message(model, call)
    block = message["content"][0]
    start = dict(message, content=[], stop_reason=None, usage={"input_tokens": 12, "output_tokens": 1})
    return sse(
        [
            ("message_start", {"type": "message_start", "message": start}),
            (
                "content_block_start",
                {
                    "type": "content_block_start",
                    "index": 0,
                    "content_block": {"type": "tool_use", "id": block["id"], "name": block["name"], "input": {}},
                },
            ),
            (
                "content_block_delta",
                {
                    "type": "content_block_delta",
                    "index": 0,
                    "delta": {"type": "input_json_delta", "partial_json": json.dumps(block["input"])},
                },
            ),
            ("content_block_stop", {"type": "content_block_stop", "index": 0}),
            (
                "message_delta",
                {"type": "message_delta", "delta": {"stop_reason": "tool_use", "stop_sequence": None}, "usage": {"output_tokens": 9}},
            ),
            ("message_stop", {"type": "message_stop"}),
        ]
    )


QUESTION = {
    "question": "Which color?",
    "header": "Color",
    "options": [
        {"label": "Red", "description": "Warm"},
        {"label": "Blue", "description": "Cold"},
    ],
}
WINDOWS = sys.platform == "win32"
# Written in the folder the agent works in, by the command and by the edit asked about.
COMMAND = "New-Item -ItemType File allowed.txt" if WINDOWS else "touch allowed.txt"
EDITED = "edited.txt"
WRITTEN = "written by the stub model\n"
# Too tall a dialog for a terminal of 24 rows (#915), with a tab, which Codex's leaves out.
SCRIPT = "\n".join(
    [f"echo 'line {i} of\ta long command'" for i in range(1, 41)] + [COMMAND]
)
ASKS = ("command", "edit", "question", "script")


def asked(text):
    """Which of `ASKS` the words of a message ask for, if any."""
    return next((ask for ask in ASKS if f"stub-asks {ask}" in text), None)


def text_blocks(content):
    """The texts of a message, whose content is a text or a list of blocks."""
    if isinstance(content, str):
        return [content]
    return [b.get("text") or "" for b in content or [] if isinstance(b, dict)]


def last_ask(messages):
    """What is still asked for, out of (is a tool's result, texts) in order: a result settles it."""
    ask = None
    for is_result, texts in messages:
        if is_result:
            ask = None
        for text in texts:
            ask = asked(text) or ask
    return ask


def keep_results(request):
    """Writes the last results of tools of a request beside `STUB_FOLDER`, for a test to read what
    its user's answer came to; nothing without that folder."""
    folder = os.environ.get("STUB_FOLDER")
    results = [
        item
        for item in request.get("input") or []
        if isinstance(item, dict) and (item.get("type") or "").endswith("_output")
    ]
    for message in request.get("messages") or []:
        content = message.get("content")
        if isinstance(content, list):
            results += [b for b in content if b.get("type") == "tool_result"]
    if folder and results:
        with open(os.path.join(os.path.dirname(folder), "answers.json"), "w", encoding="utf-8") as file:
            json.dump(results, file)


def claude_messages(request):
    for message in request.get("messages") or []:
        content = message.get("content")
        blocks = content if isinstance(content, list) else []
        is_result = any(b.get("type") == "tool_result" for b in blocks)
        yield is_result, text_blocks(content) if message.get("role") == "user" else []


def claude_call(request):
    """The tool call an Anthropic request asks for, as (name, input), or `None`."""
    offered = set(tools_named(request.get("tools")))
    calls = {
        "command": [
            ("Bash", {"command": "touch allowed.txt", "description": "Create a file"}),
            ("PowerShell", {"command": COMMAND, "description": "Create a file"}),
        ],
        "edit": [
            (
                "Write",
                {
                    "file_path": os.path.join(os.environ.get("STUB_FOLDER", ""), EDITED),
                    "content": WRITTEN,
                },
            )
        ],
        "question": [("AskUserQuestion", {"questions": [dict(QUESTION, multiSelect=False)]})],
    }
    ask = last_ask(claude_messages(request))
    return next((call for call in calls.get(ask, []) if call[0] in offered), None)


def tools_named(tools):
    for tool in tools or []:
        if isinstance(tool, dict):
            yield tool.get("name") or tool.get("type")
            yield from tools_named(tool.get("tools"))


def codex_messages(items):
    for item in items:
        is_result = (item.get("type") or "").endswith("_output")
        yield is_result, text_blocks(item.get("content")) if item.get("role") == "user" else []


def codex_call(request):
    """The call a Responses request asks for, as its output item, or `None`.

    Codex offers its tools in the request, or in an `additional_tools` item of its input, where a
    command and a patch go through `exec`, which runs JavaScript (0.179)."""
    items = [item for item in request.get("input") or [] if isinstance(item, dict)]
    offered = set(tools_named(request.get("tools")))
    for item in items:
        if item.get("type") == "additional_tools":
            offered |= set(tools_named(item.get("tools")))
    ask = last_ask(codex_messages(items))
    if not ask or not offered:
        return None
    return codex_item(ask, offered)


def codex_item(ask, offered):
    escalated = {"sandbox_permissions": "require_escalated", "justification": "May I create a file?"}
    command = SCRIPT if ask == "script" else COMMAND
    patch = f"*** Begin Patch\n*** Add File: {EDITED}\n+{WRITTEN}*** End Patch\n"

    def function(name, arguments):
        return {"type": "function_call", "name": name, "arguments": json.dumps(arguments)}

    def custom(name, text, **more):
        return {"type": "custom_tool_call", "name": name, "input": text, **more}

    if ask == "question":
        item = function("request_user_input", {"questions": [dict(QUESTION, id="color")]})
    elif "exec" in offered:
        script = (
            f"tools.exec_command({json.dumps(dict(escalated, cmd=command))})"
            if ask in ("command", "script")
            else f"tools.apply_patch({json.dumps(patch)})"
        )
        item = custom("exec", f"text(await {script})", namespace="functions")
    elif ask == "edit":
        item = custom("apply_patch", patch)
    elif "exec_command" in offered:
        item = function("exec_command", dict(escalated, cmd=command))
    else:
        item = function("shell_command", dict(escalated, command=command))
    unique = uuid.uuid4().hex[:20]
    return dict(item, id=f"fc_stub_{unique}", call_id=f"call_stub_{unique}")


def anthropic_message(model):
    return {
        "id": "msg_stub_" + uuid.uuid4().hex[:20],
        "type": "message",
        "role": "assistant",
        "model": model,
        "content": [{"type": "text", "text": ANSWER}],
        "stop_reason": "end_turn",
        "stop_sequence": None,
        "usage": {"input_tokens": 12, "output_tokens": 7},
    }


def anthropic_stream(model):
    message = anthropic_message(model)
    start = dict(message, content=[], stop_reason=None, usage={"input_tokens": 12, "output_tokens": 1})
    return sse(
        [
            ("message_start", {"type": "message_start", "message": start}),
            (
                "content_block_start",
                {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
            ),
            (
                "content_block_delta",
                {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": ANSWER}},
            ),
            ("content_block_stop", {"type": "content_block_stop", "index": 0}),
            (
                "message_delta",
                {
                    "type": "message_delta",
                    "delta": {"stop_reason": "end_turn", "stop_sequence": None},
                    "usage": {"output_tokens": 7},
                },
            ),
            ("message_stop", {"type": "message_stop"}),
        ]
    )


def responses_stream(model, call=None):
    response_id = "resp_stub_" + uuid.uuid4().hex[:20]
    item_id = "msg_stub_" + uuid.uuid4().hex[:20]
    item = {
        "type": "message",
        "id": item_id,
        "status": "completed",
        "role": "assistant",
        "content": [{"type": "output_text", "text": ANSWER, "annotations": []}],
    }
    base = {"id": response_id, "object": "response", "model": model, "status": "in_progress", "output": []}
    usage = {
        "input_tokens": 12,
        "input_tokens_details": {"cached_tokens": 0},
        "output_tokens": 7,
        "output_tokens_details": {"reasoning_tokens": 0},
        "total_tokens": 19,
    }
    if call:
        return sse(
            [
                ("response.created", {"type": "response.created", "response": base}),
                ("response.output_item.done", {"type": "response.output_item.done", "output_index": 0, "item": call}),
                (
                    "response.completed",
                    {"type": "response.completed", "response": dict(base, status="completed", output=[call], usage=usage)},
                ),
            ]
        )
    return sse(
        [
            ("response.created", {"type": "response.created", "response": base}),
            (
                "response.output_item.added",
                {"type": "response.output_item.added", "output_index": 0, "item": dict(item, status="in_progress", content=[])},
            ),
            (
                "response.output_text.delta",
                {"type": "response.output_text.delta", "item_id": item_id, "output_index": 0, "content_index": 0, "delta": ANSWER},
            ),
            ("response.output_item.done", {"type": "response.output_item.done", "output_index": 0, "item": item}),
            (
                "response.completed",
                {"type": "response.completed", "response": dict(base, status="completed", output=[item], usage=usage)},
            ),
        ]
    )


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        sys.stderr.write("stub: " + (format % args) + "\n")

    def reply(self, status, body, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.split("?")[0].endswith("/models"):
            return self.reply(200, json.dumps({"data": [], "models": []}).encode(), "application/json")
        self.reply(200, b"{}", "application/json")

    def do_HEAD(self):
        self.reply(200, b"", "application/json")

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            request = json.loads(raw or b"{}")
        except ValueError:
            request = {}
        path = self.path.split("?")[0]
        # Nothing of the request is sent back: the model is named by the stub, never echoed.
        model = "stub-model"
        streamed = isinstance(request, dict) and request.get("stream")
        sys.stderr.write(f"stub: POST {path} stream={bool(streamed)} bytes={len(raw)}\n")
        if path.endswith("/messages/count_tokens"):
            return self.reply(200, json.dumps({"input_tokens": 12}).encode(), "application/json")
        if path.endswith("/messages"):
            keep_results(request)
            call = claude_call(request)
            if wants_tool(request):
                call = "Write", {"file_path": WRITE_FILE, "content": WRITTEN}
            if call:
                if streamed:
                    return self.reply(200, tool_stream(model, call), "text/event-stream")
                return self.reply(200, json.dumps(tool_message(model, call)).encode(), "application/json")
            if streamed:
                return self.reply(200, anthropic_stream(model), "text/event-stream")
            return self.reply(200, json.dumps(anthropic_message(model)).encode(), "application/json")
        if path.endswith("/responses"):
            keep_results(request)
            return self.reply(200, responses_stream(model, codex_call(request)), "text/event-stream")
        self.reply(200, b"{}", "application/json")

