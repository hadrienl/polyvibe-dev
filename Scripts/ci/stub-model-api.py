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

It is a module: `record-agent-transcripts.py` serves its `Handler` on 127.0.0.1, on a free port.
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


def tool_message(model):
    return {
        "id": "msg_stub_" + uuid.uuid4().hex[:20],
        "type": "message",
        "role": "assistant",
        "model": model,
        "content": [
            {
                "type": "tool_use",
                "id": "toolu_stub_" + uuid.uuid4().hex[:20],
                "name": "Write",
                "input": {"file_path": WRITE_FILE, "content": "written by the stub model\n"},
            }
        ],
        "stop_reason": "tool_use",
        "stop_sequence": None,
        "usage": {"input_tokens": 12, "output_tokens": 9},
    }


def tool_stream(model):
    message = tool_message(model)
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
                    "content_block": {"type": "tool_use", "id": block["id"], "name": "Write", "input": {}},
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


def responses_stream(model):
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
            if wants_tool(request):
                if streamed:
                    return self.reply(200, tool_stream(model), "text/event-stream")
                return self.reply(200, json.dumps(tool_message(model)).encode(), "application/json")
            if streamed:
                return self.reply(200, anthropic_stream(model), "text/event-stream")
            return self.reply(200, json.dumps(anthropic_message(model)).encode(), "application/json")
        if path.endswith("/responses"):
            return self.reply(200, responses_stream(model), "text/event-stream")
        self.reply(200, b"{}", "application/json")

