"""Lab #905: the store, the rollouts and the settings of the fake Codex. prepare.py <data> <home> <bin> <work>"""
import copy, datetime, json, os, pathlib, sys, time, uuid
data, home, binaries, work = map(pathlib.Path, sys.argv[1:5])
fixture = json.loads((pathlib.Path(__file__).parents[3] / "Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json").read_text("utf-8"))
template, sessions, coordinator = fixture["sessions"][1], [], None
stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
folder = home / "sessions" / datetime.datetime.now().strftime("%Y/%m/%d")
folder.mkdir(parents=True, exist_ok=True)
mode = os.environ.get("LAB_MODE", "")
resets = (int(time.time() + int(os.environ.get("LAB_RESET", "110"))) // 60 + 1) * 60 if os.environ.get("LAB_QUOTA") == "1" else 0
refusal = ("You\u2019ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage "
           "to purchase more credits or try again at " + datetime.datetime.fromtimestamp(resets).strftime("%I:%M %p").lstrip("0") + ".")
for index in range(4 if mode else 6):
    identifier = f"01a2538a-{index:04d}-7200-a63f-95c570279e26"
    place = work / f"project-{index}"
    place.mkdir(parents=True, exist_ok=True)
    made = copy.deepcopy(template)
    made.pop("statusHistory", None); made.pop("template", None)
    made["lifecycle"] = {"createdAt": stamp, "startedAt": stamp, "updatedAt": stamp, "closedAt": stamp, "status": "closed"}
    made.update(id=str(uuid.uuid4()).upper(), name="Coordinator" if index == 0 else f"Codex {index}", rank=index, taskStatus="doing",
                agent={"providerID": "codex", "resumeIdentifier": identifier},
                repositories=[{"id": str(uuid.uuid4()).upper(), "path": str(place)}])
    if index == 0:
        made["coordination"] = {"role": "coordinator"}
        coordinator = identifier
    elif mode == "replay":
        made["coordination"] = {"role": "child", "coordinator": sessions[0]["id"]}
    sessions.append(made)
    with open(folder / f"rollout-{datetime.datetime.now():%Y-%m-%dT%H-%M-%S}-{identifier}.jsonl", "w", encoding="utf-8", newline="\n") as out:
        out.write(json.dumps({"timestamp": stamp, "type": "session_meta", "payload": {"session_id": identifier, "id": identifier, "timestamp": stamp, "cwd": str(place), "cli_version": "0.180.0"}}) + "\n")
        if mode == "replay":
            # Stopped at the limit before the application was opened again, as the tester's were.
            turn = str(uuid.uuid4())
            for payload in [
                {"type": "item_completed", "item": {"type": "UserMessage", "id": f"u{index}", "content": [{"type": "text", "text": "Go on, please"}]}},
                {"type": "item_completed", "item": {"type": "AgentMessage", "id": f"a{index}", "content": [{"type": "text", "text": "## Result\n\nOne thing is left."}]}},
                {"type": "task_complete", "turn_id": turn, "root_turn_id": turn, "last_agent_message": None,
                 "error": {"message": refusal, "codex_error_info": "usage_limit_exceeded"}}]:
                out.write(json.dumps({"timestamp": stamp, "type": "event_msg", "payload": payload}, ensure_ascii=False, separators=(",", ":")) + "\n")
fixture["sessions"] = sessions
data.mkdir(parents=True, exist_ok=True)
(data / "sessions.json").write_text(json.dumps(fixture), "utf-8")
if os.environ.get("LAB_WEB") == "1":
    # The web view was open at both of the tester's stops: one page in each session but the last.
    (data / "Browser").mkdir(exist_ok=True)
    for index, made in enumerate(sessions):
        tab = str(uuid.uuid4()).upper()
        (data / "Browser" / f"{made['id']}.json").write_text(json.dumps({
            "tabs": [{"id": tab, "url": f"http://127.0.0.1:8506/{('one', 'two', 'agent', 'one')[index]}", "title": "Page", "openedBy": "user", "isAgentDriven": False, "isPinned": False}],
            "activeTabID": tab, "isVisible": True, "groups": [], "nextGroupNumber": 1}), "utf-8")
(binaries / "config.json").write_text(json.dumps({"coordinator": coordinator, "asks": os.environ.get("LAB_ASKS") == "1", "mode": mode, "resets": resets, "steps": 6, "pause": 1.0 if os.environ.get("LAB_ASKS") == "1" else 0.25, "rest": 2.0, "work": str(work)}), "utf-8")
(binaries / "python.txt").write_text(sys.executable, "utf-8")
