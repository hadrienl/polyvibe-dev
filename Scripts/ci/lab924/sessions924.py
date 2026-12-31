"""Lab #924: <count> Codex sessions, all closed, the first two with a long conversation. sessions924.py <data> <home> <bin> <work> <count>"""
import copy, datetime, json, pathlib, sys, uuid
data, home, binaries, work = map(pathlib.Path, sys.argv[1:5]); count = int(sys.argv[5])
SIZES = [float(x) for x in sys.argv[6].split(",")] if len(sys.argv) > 6 else []  # megabytes, by session
OUTPUT = "".join(f"Sources/App/Model.swift:{n}: let value{n} = \"text {n}\" // checked\n" for n in range(120))
fixture = json.loads((pathlib.Path(__file__).parents[3] / "Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json").read_text("utf-8"))
template, sessions = fixture["sessions"][1], []
now = datetime.datetime.now(datetime.timezone.utc); stamp = now.strftime("%Y-%m-%dT%H:%M:%S.000Z")
folder = home / "sessions" / datetime.datetime.now().strftime("%Y/%m/%d"); folder.mkdir(parents=True, exist_ok=True)
ANSWER = """Looked at `Sources/App/Model.swift`: the update is made twice.\n\n1. The **first** one comes from the window.\n2. The second one from the [timer](https://example.com/timer).\n
```swift\nfunc update() {\n  guard needsUpdate else { return }\n  needsUpdate = false\n}\n```\n\nThe tests pass."""
for index in range(count):
    identifier = f"01a2538a-{index:04d}-7200-a63f-95c570279e26"; place = work / f"project-{index}"; place.mkdir(parents=True, exist_ok=True)
    made = copy.deepcopy(template); made.pop("statusHistory", None); made.pop("template", None); made.pop("coordination", None)
    stamp = (now - datetime.timedelta(minutes=10 * index)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    made["lifecycle"] = {"createdAt": stamp, "startedAt": stamp, "updatedAt": stamp, "closedAt": stamp, "status": "closed"}
    made.update(id=str(uuid.uuid4()).upper(), name=f"Codex {index}", rank=index, taskStatus=("doing", "todo", "waiting")[index % 3] if index > 9 else "doing",
                agent={"providerID": "codex", "resumeIdentifier": identifier}, repositories=[{"id": str(uuid.uuid4()).upper(), "path": str(place)}])
    sessions.append(made)
    with open(folder / f"rollout-{datetime.datetime.now():%Y-%m-%dT%H-%M-%S}-{identifier}.jsonl", "w", encoding="utf-8", newline="\n") as out:
        def line(kind, payload): out.write(json.dumps({"timestamp": stamp, "type": kind, "payload": payload}, ensure_ascii=False, separators=(",", ":")) + "\n")
        line("session_meta", {"session_id": identifier, "id": identifier, "timestamp": stamp, "cwd": str(place), "cli_version": "0.180.0"})
        turn = -1
        while (out.tell() < SIZES[index] * 1e6) if index < len(SIZES) else (turn < 5):
            turn += 1
            for call in range(4 if SIZES else 0):
                line("response_item", {"type": "function_call", "name": "shell", "arguments": json.dumps({"command": ["rg", "-n", f"value{turn}"]}), "call_id": f"c{turn}-{call}"})
                line("response_item", {"type": "function_call_output", "call_id": f"c{turn}-{call}", "output": json.dumps({"output": OUTPUT, "metadata": {"exit_code": 0, "duration_seconds": 0.1}})})
            for kind, role, text in (("UserMessage", "user", f"Request {turn}: update the model once."), ("AgentMessage", "assistant", ANSWER)):
                line("event_msg", {"type": "item_completed", "item": {"type": kind, "id": f"{role[0]}{turn}", "content": [{"type": "text", "text": text}]}})
                line("response_item", {"type": "message", "id": f"m{role[0]}{turn}", "role": role, "content": [{"type": "input_text" if role == "user" else "output_text", "text": text}]})
fixture["sessions"] = sessions; data.mkdir(parents=True, exist_ok=True); (data / "sessions.json").write_text(json.dumps(fixture), "utf-8")
(binaries / "config.json").write_text(json.dumps({"coordinator": "", "asks": False, "mode": "", "resets": 0, "steps": 6, "pause": 0.4, "rest": 1.0, "work": str(work)}), "utf-8")
(binaries / "python.txt").write_text(sys.executable, "utf-8")
