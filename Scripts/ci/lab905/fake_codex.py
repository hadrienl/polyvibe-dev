"""Lab #905: Codex at its usage limit, as Polyvibe sees it: rollout, hooks, app-server, tools."""
import datetime, json, os, pathlib, random, subprocess, sys, time, traceback, uuid

HERE = pathlib.Path(__file__).resolve().parent
args = pathlib.Path(sys.argv[1]).read_text("utf-8").split("\0")
os.unlink(sys.argv[1])
CONFIG = json.loads((HERE / "config.json").read_text("utf-8"))
LOG = open(HERE / f"agent-{os.getpid()}.log", "a", encoding="utf-8", buffering=1)
REFUSAL = ("You\u2019ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit "
           "https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 11:42 PM.")
if CONFIG["resets"]:
    REFUSAL = REFUSAL.replace("11:42 PM", datetime.datetime.fromtimestamp(CONFIG["resets"]).strftime("%I:%M %p").lstrip("0"))
ANSWER = """## Result\n\nLooked at `Sources/App/Model.swift` and [the file](C:\\\\work\\\\a b\\\\Model.swift#L12).\n
| File | State |\n|---|---|\n| `a.swift` | **done** |\n| b.swift | see https://example.com/x), |\n
1. One\n2. Two\n   - nested\n\n> quoted\n\n```swift\nlet x = 1\n```\n"""


def now():
    return datetime.datetime.now(datetime.timezone.utc)


def stamp():
    return now().strftime("%Y-%m-%dT%H:%M:%S.") + f"{now().microsecond // 1000:03d}Z"


def is_back():
    return bool(CONFIG["resets"]) and time.time() >= CONFIG["resets"]


def resets():
    return CONFIG["resets"] + (18000 if is_back() else 0) if CONFIG["resets"] else int(time.time()) + 7200


def limits(percent=100):
    reset = resets()
    if is_back(): percent = 3
    return {"limitId": "codex", "planType": "plus",
            "primary": {"usedPercent": percent, "windowDurationMins": 300, "resetsAt": reset},
            "secondary": {"usedPercent": 63, "windowDurationMins": 10080, "resetsAt": reset + 400000}}


def app_server():
    calls = 0
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        LOG.write("app-server " + str(message.get("method")) + "\n")
        if "id" not in message:
            continue
        method, reply = message.get("method"), {"id": message["id"]}
        if method == "initialize":
            reply["result"] = {"userAgent": "codex/0.180.0", "codexHome": os.environ.get("CODEX_HOME", "")}
        elif method == "account/rateLimits/read":
            # Refused, empty or full, in turn.
            kind = "full" if CONFIG["resets"] else random.choice(["full", "full", "empty", "refused"])
            if kind == "full": reply["result"] = {"rateLimits": limits()}
            elif kind == "empty": reply["result"] = {"rateLimits": {"primary": None, "secondary": None}}
            else: reply["error"] = {"code": -32000, "message": "usage limit reached (429)"}
        elif method == "hooks/list":
            reply["result"] = {"data": []}
        elif method == "skills/list":
            reply["result"] = {"data": []}
        else:
            reply["error"] = {"code": -32601, "message": "unknown method"}
        print(json.dumps(reply, separators=(",", ":")), flush=True)  # Compact, as Codex writes it: Polyvibe looks for {"id":1,


class Bridge:
    """The vibe-sessions tools, by the very bridge Codex would start."""
    def __init__(self):
        values = [args[i + 1] for i, a in enumerate(args[:-1]) if a == "-c"]
        def read(key):
            found = [v.split("=", 1)[1] for v in values if v.startswith(f"mcp_servers.vibe-sessions.{key}=")]
            return json.loads(found[0]) if found else None
        command, arguments = read("command"), read("args")
        if not command:
            raise RuntimeError("no vibe-sessions server in the arguments: " + repr(args)[:3000])
        self.process = subprocess.Popen([command, *arguments], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=LOG, text=True, encoding="utf-8", bufsize=1)
        self.number = 0
        self.ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "codex", "version": "0.180.0"}})
        self.say({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def say(self, message):
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()

    def ask(self, method, params):
        self.number += 1
        self.say({"jsonrpc": "2.0", "id": self.number, "method": method, "params": params})
        while True:
            line = self.process.stdout.readline()
            if not line:
                raise RuntimeError("the bridge ended")
            message = json.loads(line)
            if message.get("id") == self.number:
                LOG.write(f"{method} {json.dumps(params)[:160]} -> {line[:400]}\n")
                return message

    def call(self, tool, **arguments):
        answer = self.ask("tools/call", {"name": tool, "arguments": arguments})
        return " ".join(c.get("text", "") for c in answer.get("result", {}).get("content", []))


def offer_update():
    """The update Codex offers as it starts, before any hook; gone at the first key."""
    import msvcrt
    (HERE / f"running-{uuid.uuid4()}").write_text(str(os.getpid()))
    print("\r\n  Update available \u00b7 0.177.1 \u2192 0.180.0\r\n  Release notes: https://github.com/openai/codex/releases/latest\r\n\r\n"
          "\u203a 1. Update now (runs `npm install -g @openai/codex`)\r\n  2. Skip\r\n  3. Skip until next version\r\n\r\n"
          "  enter continue \u00b7 esc skip\r\n", end="", flush=True)
    until, keys = time.time() + (600 if CONFIG.get("mode") else 40), ""
    while time.time() < until and not keys:
        while msvcrt.kbhit(): keys += msvcrt.getwch()
        time.sleep(0.05)
    LOG.write(f"update answered {keys!r}\n")
    print("\x1b[2J\x1b[H", end="", flush=True)


def interactive():
    LOG.write(repr(args)[:4000] + "\n")
    if CONFIG["asks"] and not (CONFIG.get("mode") == "children" and args[0] == "resume"): offer_update()
    cwd = next((args[i + 1] for i, a in enumerate(args[:-1]) if a in ("-C", "--cd")), os.getcwd())
    home = pathlib.Path(os.environ["CODEX_HOME"]) / "sessions"
    resumed = args[0] == "resume"
    if resumed:
        identifier = args[args.index("--") + 1]
        rollout = next(home.rglob(f"*-{identifier}.jsonl"))
    else:
        milliseconds = int(time.time() * 1000)
        raw = bytearray(milliseconds.to_bytes(6, "big") + os.urandom(10))
        raw[6], raw[8] = 0x70 | raw[6] & 15, 0x80 | raw[8] & 63
        identifier = str(uuid.UUID(bytes=bytes(raw)))
        local = datetime.datetime.now()
        rollout = home / local.strftime("%Y/%m/%d") / f"rollout-{local:%Y-%m-%dT%H-%M-%S}-{identifier}.jsonl"
        rollout.parent.mkdir(parents=True, exist_ok=True)
    out = open(rollout, "a", encoding="utf-8", newline="\n", buffering=1)

    def write(kind, payload):
        out.write(json.dumps({"timestamp": stamp(), "type": kind, "payload": payload}, ensure_ascii=False, separators=(",", ":")) + "\n")
        out.flush()

    def hook(event, payload=""):
        path = os.environ.get("VIBE_AGENT_ACTIVITY_LOG")
        if path:
            with open(path, "ab") as log:
                log.write(f"{event}\t{int(time.time())}\t{payload}\n".encode())

    def item(kind, **fields):
        write("event_msg", {"type": "item_completed", "item": {"type": kind, "id": f"item_{uuid.uuid4()}", **fields}})

    def message(role, text):
        item("UserMessage" if role == "user" else "AgentMessage", content=[{"type": "text", "text": text}])
        write("response_item", {"type": "message", "id": f"msg_{uuid.uuid4()}", "role": role,
                                "content": [{"type": "input_text" if role == "user" else "output_text", "text": text}]})

    if not resumed:
        write("session_meta", {"session_id": identifier, "id": identifier, "timestamp": stamp(), "cwd": cwd,
                               "originator": "codex-tui", "cli_version": "0.180.0"})
    hook("SessionStart", json.dumps({"session_id": identifier}))
    (HERE / f"running-{identifier}").write_text(str(os.getpid()))
    is_coordinator = identifier == CONFIG["coordinator"]
    print("OpenAI Codex (v0.180.0)\r\n\r\n\u203a \x1b[2mAsk Codex to do anything\x1b[0m\r\n", flush=True)
    bridge, children, number = None, [], 0
    if CONFIG.get("mode"):
        # Resumed, it waits for its user; the coordinator of the first stop makes two children.
        if CONFIG["mode"] == "children" and is_coordinator:
            write("event_msg", {"type": "task_started", "turn_id": "t", "root_turn_id": "t"})
            hook("UserPromptSubmit")
            bridge = Bridge()
            for index in range(2):
                folder = pathlib.Path(CONFIG["work"]) / f"child-{index}"
                folder.mkdir(parents=True, exist_ok=True)
                time.sleep(3)
                bridge.call("session_create", name=f"Child {index}", folder=str(folder), mission="Do a small part.", start=True)
        while True: time.sleep(1)
    while True:
        number += 1
        turn = str(uuid.uuid4())
        write("event_msg", {"type": "task_started", "turn_id": turn, "root_turn_id": turn})
        hook("UserPromptSubmit")
        message("user", f"Do step {number}, please")
        for step in range(CONFIG["steps"]):
            call = f"call_{uuid.uuid4().hex}"
            write("response_item", {"type": "function_call", "name": "exec_command", "call_id": call,
                                    "arguments": json.dumps({"cmd": f"swift build --step {step}"})})
            print(f"\u2022 Ran swift build --step {step}\r", flush=True)
            time.sleep(CONFIG["pause"])
            write("response_item", {"type": "function_call_output", "call_id": call,
                                    "output": "Exit code: 0\nOutput:\n" + "line\n" * 12})
            item("CommandExecution", command=["pwsh", "-c", f"swift build --step {step}"], status="completed", exit_code=0,
                 parsed_cmd=[{"type": "unknown", "cmd": f"swift build --step {step}"}], aggregated_output="line\n" * 12)
            if step % 3 == 0: message("assistant", ANSWER)
            if step % 3 == 1: item("FileChange", status="completed", changes={
                str(pathlib.Path(cwd) / "a.swift"): {"type": "update", "unified_diff": "@@ -1 +1 @@\n-a\n+b"}})
            if is_coordinator:
                try:
                    bridge = bridge or Bridge()
                    folder = pathlib.Path(CONFIG["work"]) / f"child-{number}-{step}"
                    folder.mkdir(parents=True, exist_ok=True)
                    if CONFIG["asks"] and step % 3 == 0 and number < 30 or not CONFIG["asks"] and len(children) < 12:
                        text = bridge.call("session_create", name=f"Child {number}.{step}", folder=str(folder),
                                           mission="Do a small part.", start=CONFIG["asks"] or len(children) < 3)
                        found = [w.strip('".,()[]{}:') for w in text.replace('"', " ").split() if len(w.strip('".,()[]{}:')) == 36]
                        children += found[:1]
                        if found: bridge.call("obligation_record", destination=found[0], action="Merge it.")
                    if children:
                        child = random.choice(children)
                        bridge.call("session_set_status", id=child, status=random.choice(["todo", "waiting", "doing"]))
                        bridge.call("sessions_list")
                        bridge.call("obligations_list")
                    if number % 3 == 0: bridge.call("notify_user", message="The limit is reached.")
                except Exception:
                    LOG.write(traceback.format_exc())
                    bridge = None
        write("event_msg", {"type": "token_count", "info": {
            "total_token_usage": {"input_tokens": 9000 * number, "cached_input_tokens": 4000 * number, "output_tokens": 700 * number, "total_tokens": 9700 * number},
            "last_token_usage": {"input_tokens": 9000, "cached_input_tokens": 4000, "output_tokens": 700, "total_tokens": 9700},
            "model_context_window": 272000}, "rate_limits": {
            "limit_id": "codex", "primary": {"used_percent": 3.0 if is_back() else 100.0, "window_minutes": 300, "resets_at": resets()},
            "secondary": {"used_percent": 63.0, "window_minutes": 10080, "resets_at": int(time.time()) + 400000}}})
        if is_back():
            message("assistant", ANSWER)
            write("event_msg", {"type": "task_complete", "turn_id": turn, "root_turn_id": turn, "last_agent_message": ANSWER})
            hook("Stop")
            time.sleep(CONFIG["rest"])
            continue
        write("event_msg", {"type": "error", "message": REFUSAL, "codex_error_info": "usage_limit_exceeded"})
        write("event_msg", {"type": "task_complete", "turn_id": turn, "root_turn_id": turn, "last_agent_message": None,
                            "error": {"message": REFUSAL, "codex_error_info": "usage_limit_exceeded"}})
        print("\u25a0 " + REFUSAL + "\r\n\r\n\u203a \x1b[2mAsk Codex to do anything\x1b[0m\r\n", flush=True)
        # No Stop hook after an error: the rollout alone says that the turn ended.
        LOG.write(f"turn {number} refused\n")
        # Stopped at the limit, as Codex is, until it is back; the coordinator goes on creating.
        if is_coordinator or not CONFIG["resets"]:
            time.sleep(2)
        else:
            # At its prompt until it is told to go on: by Polyvibe, once the quota is back.
            import msvcrt
            typed = ""
            while "\r" not in typed and time.time() < CONFIG["resets"] + 300:
                while msvcrt.kbhit(): typed += msvcrt.getwch()
                time.sleep(0.1)
            LOG.write(f"went on with {typed[:80]!r}, back: {is_back()}\n")
        # A child whose agent stops for good at the limit.
        if not is_coordinator and not resumed and number == (2 if CONFIG["asks"] else 3):
            hook("SessionEnd")
            return 1


try:
    if args[0] == "login": print("Logged in using ChatGPT"); sys.exit(0)
    if args[0] == "app-server" or "app-server" in args[:6]: app_server(); sys.exit(0)
    if "exec" in args[:1] or "debug" in args[:1]: sys.exit(1)
    sys.exit(interactive())
except SystemExit: raise
except BaseException:
    LOG.write(traceback.format_exc()); raise
