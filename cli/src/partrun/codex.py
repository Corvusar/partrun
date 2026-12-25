"""The local Codex App Server, spoken over stdio as tested in PR-02.

The bridge starts its own App Server. It never attaches to the desktop's process,
never archives a thread and never forks one. A thread that another process holds
raises `Busy`, and the relay waits for it.
"""
import json
import os
import queue
import shlex
import shutil
import subprocess
import threading
from pathlib import Path

from partrun import __version__

BUNDLED = "/usr/lib/chatgpt/resources/codex"
ACTIVITY = {"commandExecution": "command", "fileChange": "fileChange", "webSearch": "webSearch",
            "mcpToolCall": "toolCall", "dynamicToolCall": "toolCall", "plan": "plan"}
# Requests the relay forwards to the engineer, and the kind of decision each needs.
FORWARD = {
    "item/commandExecution/requestApproval": "command",
    "execCommandApproval": "command",
    "item/fileChange/requestApproval": "fileChange",
    "applyPatchApproval": "fileChange",
    "item/tool/requestUserInput": "question",
}
LEGACY = {"execCommandApproval", "applyPatchApproval"}
LATER = "I need to check. I'll reply later."


class AgentError(Exception):
    """The agent refused a request. Nothing was started."""

    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


class Busy(AgentError):
    """Another process, usually the desktop app, is the thread's writer."""


class Gone(Exception):
    """The App Server stopped answering. Whether the last request took effect is unknown."""


def command():
    if configured := os.environ.get("PARTRUN_CODEX"):
        return shlex.split(configured)
    found = shutil.which("codex") or (BUNDLED if Path(BUNDLED).exists() else None)
    if not found:
        raise AgentError("Can't find Codex. Install the Codex app or CLI, or set PARTRUN_CODEX.", "agent_missing")
    return [found]


class AppServer:
    def __init__(self):
        self.process = subprocess.Popen([*command(), "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, text=True, encoding="utf-8")
        self.inbox = queue.Queue()
        self.replies = {}
        self.lock = threading.Lock()
        self.ids = 0
        threading.Thread(target=self.read, daemon=True).start()
        self.request("initialize", {"clientInfo": {"name": "partrun_bridge", "title": "PartRun relay",
                                                   "version": __version__},
                                    "capabilities": {"experimentalApi": False, "requestAttestation": False}})
        self.send({"method": "initialized"})

    def read(self):
        for line in self.process.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if "id" in message and "method" not in message:
                with self.lock:
                    waiter = self.replies.pop(message["id"], None)
                if waiter:
                    waiter.put(message)
            else:
                self.inbox.put(message)
        self.inbox.put(None)
        with self.lock:
            for waiter in self.replies.values():
                waiter.put(None)
            self.replies.clear()

    def send(self, message):
        try:
            self.process.stdin.write(json.dumps(message) + "\n")
            self.process.stdin.flush()
        except (OSError, ValueError) as error:
            raise Gone() from error

    def request(self, method, params, timeout=120):
        waiter = queue.Queue(1)
        with self.lock:
            self.ids += 1
            ident = self.ids
            self.replies[ident] = waiter
        self.send({"id": ident, "method": method, "params": params})
        try:
            reply = waiter.get(timeout=timeout)
        except queue.Empty:
            raise Gone() from None
        if reply is None:
            raise Gone()
        if error := reply.get("error"):
            raise AgentError(error.get("message", "error"), error.get("code"))
        return reply.get("result") or {}

    def next(self, timeout):
        """The next notification or request from the App Server, or None when there was none in time."""
        try:
            message = self.inbox.get(timeout=timeout)
        except queue.Empty:
            return None
        if message is None:
            self.inbox.put(None)
            raise Gone()
        return message

    def respond(self, ident, result=None, error=None):
        self.send({"id": ident, **({"error": error} if error else {"result": result})})

    def close(self):
        try:
            self.process.stdin.close()
        except OSError:
            pass
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()


class Codex:
    name = "codex"

    def __init__(self):
        self.server = None

    def connect(self):
        if self.server is None or self.server.process.poll() is not None:
            self.server = AppServer()
        return self.server

    def reset(self):
        if self.server:
            self.server.close()
        self.server = None

    def threads(self, cwd):
        result = self.connect().request("thread/list", {"cwd": cwd, "limit": 25})
        return [{"id": t["id"], "name": t.get("name") or t.get("preview") or "", "updated": t.get("updatedAt"),
                 "cwd": t["cwd"]} for t in result.get("data", [])]

    def thread(self, thread_id):
        thread = self.connect().request("thread/read", {"threadId": thread_id})["thread"]
        return {"id": thread["id"], "name": thread.get("name") or thread.get("preview") or "", "cwd": thread["cwd"]}

    def find(self, thread_id, client_id, pages=4):
        """The turn this relay started with `client_id`, from the saved history, or None."""
        cursor = None
        for _ in range(pages):
            page = self.connect().request("thread/turns/list", {
                "threadId": thread_id, "limit": 25, "sortDirection": "desc", "itemsView": "full", "cursor": cursor})
            for turn in page.get("data", []):
                items = turn.get("items") or []
                if turn.get("clientTurnId") == client_id or any(
                        i.get("type") == "userMessage" and i.get("clientId") == client_id for i in items):
                    return {"id": turn["id"], "status": turn["status"], "items": [
                        event for item in items if (event := describe(item, True))]}
            cursor = page.get("nextCursor")
            if not cursor:
                return None
        return None

    def session(self, thread_id, cwd):
        return Session(self.connect(), thread_id, cwd)


def describe(item, finished):
    """What the phone may see of one item: the agent's words, or the kind of work and how it went."""
    kind = item.get("type")
    if kind == "agentMessage":
        text = (item.get("text") or "").strip()
        return {"kind": "agent", "item": item.get("id"), "text": text[:20000]} if finished and text else None
    if kind not in ACTIVITY:
        return None
    status = "started" if not finished else {"failed": "failed", "declined": "declined"}.get(item.get("status"), "completed")
    event = {"kind": "activity", "item": item.get("id"), "type": ACTIVITY[kind], "status": status}
    if kind == "fileChange" and finished:
        event["files"] = len(item.get("changes") or [])
    return event


class Session:
    """The relay as the thread's only writer, for one turn. Leaving releases the thread to the desktop."""

    def __init__(self, server, thread_id, cwd):
        self.server, self.thread_id, self.cwd = server, thread_id, cwd
        self.items = {}
        self.waiting = {}

    def __enter__(self):
        try:
            # The same thread at the bound checkout: never a fork, never a new thread.
            self.server.request("thread/resume", {"threadId": self.thread_id, "cwd": self.cwd, "excludeTurns": True})
        except AgentError as error:
            # PR-02: resuming a thread whose writer is another process returns -32600.
            if error.code == -32600:
                raise Busy(str(error), "busy") from error
            raise
        return self

    def __exit__(self, *_):
        try:
            self.server.request("thread/unsubscribe", {"threadId": self.thread_id}, timeout=10)
        except (AgentError, Gone):
            pass

    def start(self, client_id, text, photo=None):
        content = [{"type": "text", "text": text, "text_elements": []}]
        if photo:
            content.append({"type": "localImage", "path": str(photo)})
        result = self.server.request("turn/start", {
            "threadId": self.thread_id, "clientUserMessageId": client_id, "turnTrigger": "partrun", "input": content})
        return result["turn"]["id"]

    def follow(self, turn_id, report, stop, asks, poll=1.0):
        """Report each item until the turn ends, and carry the engineer's answers back. Returns the final status.

        `asks` takes each forwarded request (`open`), hands back answers or None for expired (`poll`),
        and hears about requests that went away unanswered (`close`)."""
        interrupted = False
        try:
            while True:
                if not interrupted and stop():
                    interrupted = True
                    try:
                        self.server.request("turn/interrupt", {"threadId": self.thread_id, "turnId": turn_id}, timeout=15)
                    except AgentError:
                        pass
                for key, answer in asks.poll().items():
                    if key in self.waiting:
                        ident, method, ask = self.waiting.pop(key)
                        self.server.respond(ident, response(method, ask, answer))
                message = self.server.next(poll)
                if message is None:
                    continue
                method, params = message.get("method"), message.get("params") or {}
                if "id" in message:
                    self.request(message, report, asks)
                    continue
                if method == "serverRequest/resolved":
                    # The agent stopped waiting, for example because the turn was interrupted.
                    for key in [k for k, v in self.waiting.items() if v[0] == params.get("requestId")]:
                        self.waiting.pop(key)
                        asks.close(key)
                    continue
                if params.get("turnId", params.get("turn", {}).get("id")) != turn_id:
                    continue
                if method == "item/started":
                    self.items[params["item"].get("id")] = params["item"]
                if method in ("item/started", "item/completed") and (event := describe(params["item"], method == "item/completed")):
                    report(event)
                elif method == "turn/completed":
                    return params["turn"]["status"]
        finally:
            # An answer is only good for this connection and this turn.
            for key in list(self.waiting):
                self.waiting.pop(key)
                asks.close(key)

    def request(self, message, report, asks):
        method, params = message["method"], message.get("params") or {}
        kind = FORWARD.get(method)
        ask = kind and self.describe_request(kind, method, params)
        if ask is None:
            # Permission grants, secrets, tool calls and account requests have no safe answer from a phone.
            if method == "mcpServer/elicitation/request":
                self.server.respond(message["id"], {"action": "decline", "content": None, "_meta": None})
            elif kind:
                self.server.respond(message["id"], response(method, {"type": kind}, None))
            else:
                self.server.respond(message["id"], error={"code": -32601, "message": "Not available from PartRun."})
            item = {"item/permissions/requestApproval": "permissions", "mcpServer/elicitation/request": "toolCall"}
            if (shown := kind or item.get(method)):
                report({"kind": "activity", "item": params.get("itemId"), "type": shown, "status": "declined"})
            return
        self.waiting[asks.open(ask)] = (message["id"], method, ask)

    def describe_request(self, kind, method, params):
        if kind == "question":
            questions = params.get("questions") or []
            if not questions or any(q.get("isSecret") for q in questions):
                return None
            return {"type": "question", "questions": [{
                "id": q["id"], "header": q.get("header") or "", "question": q.get("question") or "",
                "options": [{"label": o["label"], "description": o.get("description") or ""}
                            for o in (q.get("options") or [])],
                "other": bool(q.get("isOther"))} for q in questions], "ids": [q["id"] for q in questions]}
        if kind == "command":
            command = params.get("command")
            if isinstance(command, list):
                command = " ".join(command)
            return {"type": "command", "command": command or "", "cwd": params.get("cwd"),
                    "reason": params.get("reason")}
        if method == "applyPatchApproval":
            files = list((params.get("fileChanges") or {}).keys())
        else:
            files = [c.get("path") for c in (self.items.get(params.get("itemId")) or {}).get("changes") or []]
        return {"type": "fileChange", "files": [f for f in files if f], "reason": params.get("reason")}


def response(method, ask, answer):
    """The App Server's answer for a decision from the phone. None means expired or declined."""
    if ask["type"] == "question":
        if not answer:
            return {"answers": {}}
        if answer.get("decision") == "later":
            return {"answers": {key: {"answers": [LATER]} for key in ask["ids"]}}
        return {"answers": {key: {"answers": values} for key, values in answer["answers"].items()}}
    allowed = bool(answer) and answer.get("decision") == "accept"
    if method in LEGACY:
        return {"decision": "approved" if allowed else {"denied": {"rejection": "Declined from PartRun."}}}
    # Allow once only. The relay never grants a standing permission.
    return {"decision": "accept" if allowed else "decline"}
