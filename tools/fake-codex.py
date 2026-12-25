#!/usr/bin/env python3
"""A stand-in for `codex app-server`, for tools/check-relay.py. It costs no Codex usage.

History lives in the JSON file named by FAKE_CODEX_STATE, so it survives restarts like
the real thread store. The test sets `mode` there to make the next turn misbehave:
  busy         thread/resume fails with -32600, as when the desktop holds the thread
  slow         the turn takes `slow` seconds
  die_before   exit on turn/start before recording anything
  die_after    record the turn as started, then exit without answering
  approve      ask to run a command and wait for the decision
  ask          ask a multiple-choice question and wait for the answer
`mode` resets to normal once used, except busy, which the test clears itself.
"""
import fcntl
import json
import os
import select
import sys
import time
import uuid
from contextlib import contextmanager

STATE = os.environ["FAKE_CODEX_STATE"]


def load():
    with open(STATE) as file:
        return json.load(file)


def save(state):
    scratch = f"{STATE}.{os.getpid()}"
    with open(scratch, "w") as file:
        json.dump(state, file)
    os.replace(scratch, STATE)


@contextmanager
def editing():
    """Load, change and save the state under the lock the test also takes, so neither side
    overwrites the other's change with a stale copy."""
    with open(STATE + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load()
        yield state
        save(state)


def send(message):
    try:
        sys.stdout.write(json.dumps(message) + "\n")
        sys.stdout.flush()
    except OSError:
        pass  # The client went away. The turn still finishes and is saved.


def thread_view(thread_id, thread):
    return {"id": thread_id, "name": thread["name"], "preview": "", "cwd": thread["cwd"], "updatedAt": 1765800000,
            "status": {"type": "notLoaded"}}


def error(ident, code, text):
    send({"id": ident, "error": {"code": code, "message": text}})


def run_turn(ident, params):
    with editing() as state:
        thread = state["threads"][params["threadId"]]
        mode, slow, cwd = state.get("mode", "normal"), state.get("slow", 4), thread["cwd"]
        state["starts"] = state.get("starts", 0) + 1
        # The mode applies to this turn only.
        state["mode"] = "normal"
        if mode == "die_before":
            save(state)
            os._exit(1)
        turn = {"id": str(uuid.uuid4()), "clientTurnId": None, "status": "inProgress", "items": [
            {"type": "userMessage", "id": str(uuid.uuid4()), "clientId": params.get("clientUserMessageId"),
             "content": params["input"]}]}
        thread["turns"].append(turn)
        if mode == "die_after":
            # The real store keeps the user message, and the turn is cut short.
            turn["status"] = "interrupted"
            save(state)
            os._exit(1)
    send({"id": ident, "result": {"turn": {**turn, "items": []}}})
    tid, turn_id = params["threadId"], turn["id"]
    send({"method": "turn/started", "params": {"threadId": tid, "turn": {"id": turn_id}}})
    def wait_for(ident):
        while line := sys.stdin.readline():
            reply = json.loads(line)
            if reply.get("id") == ident:
                return reply
        return {}

    command = {"type": "commandExecution", "id": "cmd-1", "status": "inProgress", "command": "secret --token abc"}
    send({"method": "item/started", "params": {"threadId": tid, "turnId": turn_id, "item": command}})
    outcome = "completed"
    text = "Reply to: " + params["input"][0]["text"]
    if mode == "approve":
        send({"id": "approve-1", "method": "item/commandExecution/requestApproval",
              "params": {"threadId": tid, "turnId": turn_id, "itemId": "cmd-1", "command": "make flash",
                         "cwd": cwd + "/firmware", "reason": "Flash the board"}})
        decision = wait_for("approve-1").get("result", {}).get("decision")
        outcome = "completed" if decision == "accept" else "declined"
        text = f"Command decision: {decision}"
    elif mode == "ask":
        send({"id": "ask-1", "method": "item/tool/requestUserInput",
              "params": {"threadId": tid, "turnId": turn_id, "itemId": "q-1", "isBlocking": True, "questions": [
                  {"id": "build", "header": "Build", "question": "Indoor or outdoor?", "isOther": False,
                   "isSecret": False, "options": [{"label": "Indoor", "description": "Prototype"},
                                                  {"label": "Outdoor", "description": "Field build"}]}]}})
        answers = wait_for("ask-1").get("result", {}).get("answers", {})
        text = "Answers: " + json.dumps(answers, sort_keys=True)
    images = [i for i in params["input"] if i.get("type") == "localImage"]
    if images:
        with open(images[0]["path"], "rb") as file:
            data = file.read()
        with editing() as state:
            state["photo"] = {"bytes": len(data), "exif": b"Exif" in data, "path": images[0]["path"]}
        text += f" (photo, {len(data)} bytes)"
    command = {**command, "status": outcome, "aggregatedOutput": "PRIVATE OUTPUT"}
    send({"method": "item/completed", "params": {"threadId": tid, "turnId": turn_id, "item": command}})
    if mode == "slow":
        deadline = time.time() + slow
        while time.time() < deadline:
            if not select.select([sys.stdin], [], [], .1)[0]:
                continue
            line = sys.stdin.readline()
            if not line:
                time.sleep(.1)  # The client went away. Finish anyway, as an agent would.
                continue
            request = json.loads(line)
            if request.get("method") == "turn/interrupt":
                with editing() as state:
                    state["threads"][tid]["turns"][-1]["status"] = "interrupted"
                send({"id": request["id"], "result": {}})
                break
    reply = {"type": "agentMessage", "id": f"msg-{turn_id}", "text": text}
    send({"method": "item/completed", "params": {"threadId": tid, "turnId": turn_id, "item": reply}})
    with editing() as state:
        current = state["threads"][tid]["turns"][-1]
        if current["status"] == "inProgress":
            current["status"] = "completed"
        current["items"] += [command, reply]
    send({"method": "turn/completed", "params": {"threadId": tid, "turn": {"id": turn_id, "status": current["status"]}}})


def main():
    if sys.argv[1:] != ["app-server"]:
        sys.exit("usage: fake-codex.py app-server")
    for line in sys.stdin:
        message = json.loads(line)
        method, params, ident = message.get("method"), message.get("params") or {}, message.get("id")
        if ident is None:
            continue
        state = load()
        threads = state["threads"]
        if method == "initialize":
            send({"id": ident, "result": {"userAgent": "fake"}})
        elif method == "thread/list":
            send({"id": ident, "result": {"data": [thread_view(k, v) for k, v in threads.items()
                                                   if v["cwd"] == params.get("cwd")], "nextCursor": None}})
        elif params.get("threadId") not in threads:
            error(ident, -32600, "thread not found")
        elif method == "thread/read":
            send({"id": ident, "result": {"thread": thread_view(params["threadId"], threads[params["threadId"]])}})
        elif method == "thread/resume":
            if state.get("mode") == "busy":
                error(ident, -32600, "thread has an active writer")
            else:
                with editing() as fresh:
                    fresh.setdefault("resumes", []).append(params)
                send({"id": ident, "result": {"thread": thread_view(params["threadId"], threads[params["threadId"]])}})
        elif method == "thread/unsubscribe":
            with editing() as fresh:
                fresh["unsubscribes"] = fresh.get("unsubscribes", 0) + 1
            send({"id": ident, "result": {}})
        elif method == "thread/turns/list":
            turns = list(reversed(threads[params["threadId"]]["turns"]))
            send({"id": ident, "result": {"data": turns, "nextCursor": None}})
        elif method == "turn/start":
            run_turn(ident, params)
        elif method == "turn/interrupt":
            with editing() as fresh:
                fresh["threads"][params["threadId"]]["turns"][-1]["status"] = "interrupted"
            send({"id": ident, "result": {}})
        else:
            error(ident, -32601, "not supported")
    # Like the real server: a turn cut off by the client going away ends interrupted.
    with editing() as state:
        for thread in state["threads"].values():
            for turn in thread["turns"]:
                if turn["status"] == "inProgress":
                    turn["status"] = "interrupted"


if __name__ == "__main__":
    main()
