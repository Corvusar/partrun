"""The PartRun HTTP API and the credentials kept on this machine."""
import json
import os
import re
import time
from pathlib import Path
from urllib.parse import urlsplit

import httpx
import typer

from partrun import __version__

HOSTED = "https://partrun.corvusar.com"
KEY = re.compile(r"prk1\.[0-9a-f]{32}\.[A-Za-z0-9_-]{43}")
CONNECT = "Get a code in the PartRun app under Settings → Computers, then run: partrun login CODE"

MESSAGES = {
    "already_required": "The project already has this part. Change its line instead.",
    "cursor_ahead": "The activity position is ahead of the server. Try again.",
    "daily_limit": "This account has sent as much as it can today. Try again tomorrow.",
    "duplicate_project": "A project with this name already exists.",
    "engineer_required": "Agents can read, propose, create projects, and set prices and tags. Only the engineer can do this.",
    "engineer_tag": "The engineer set this tag, so only they can remove it.",
    "id_reused": "This message ID was already used for different text.",
    "computer_required": "Only a connected computer can do this.",
    "invalid_code": "That code is wrong, used or expired. Get a new one in the PartRun app.",
    "invalid_key": "This recovery key doesn't match an account on this server.",
    "invalid_request": "The server didn't accept these values.",
    "last_copy": "No iPhone has saved this model, so the server's copy may be the only one. Only the engineer can delete it, "
                 "in the PartRun app under Settings → Storage.",
    "message_closed": "The message already moved on. Read the thread again.",
    "model_not_stored": "The server no longer keeps this model. Push it again to get it back.",
    "messages_collected": "This computer already has its access to messages, but can't find it. In the PartRun app, "
                          "open Settings → Computers, turn Messages off and on for it, and run this again.",
    "messages_off": "Messages are off for this computer. In the PartRun app, open Settings → Computers, "
                    "turn on Messages for it, and run this again.",
    "not_bound": "No workstation thread is bound to this project. Bind one with: partrun bridge bind",
    "part_changed": "This line now uses a different part. Read the BOM again.",
    "project_bound": "Another workstation is bound to this project. Unbind it there or revoke it first.",
    "project_deleted": "This project was deleted.",
    "proposal_closed": "This proposal was already applied or rejected.",
    "queue_full": "Twenty messages are already waiting for this thread.",
    "rate_limited": "Too many attempts. Wait a minute, then try again.",
    "record_missing": "This record doesn't exist in the workspace.",
    "stale_revision": "The line changed after this was proposed. Read the BOM and propose again.",
    "storage_full": "The account's space for 3D models is full. The engineer can free some in the PartRun app, "
                    "under Settings → Storage.",
    "stock_installed": "Some of this stock is installed in a build. Put it back first.",
    "too_many_agents": "This account has 20 computers. Disconnect one first in the PartRun app, or with: "
                       "partrun agents --revoke ID",
    "too_many_tags": "A part can have 20 tags. Remove one first.",
    "too_many_hosts": "Messages are on for 10 computers already. Turn them off for one first.",
    "too_many_pairings": "Five codes are already waiting. Use one, or wait ten minutes.",
}


class Problem(Exception):
    """Something to tell the user. `code` is stable for scripts."""

    def __init__(self, message, code="error"):
        super().__init__(message)
        self.code = code


def check_origin(value):
    value = value.strip().rstrip("/")
    try:
        url = urlsplit(value)
        url.port
    except ValueError:
        url = urlsplit("")
    local = url.scheme == "http" and url.hostname in ("localhost", "127.0.0.1", "::1")
    if not url.hostname or url.username or url.password or url.query or url.fragment or not (
            url.scheme == "https" or local):
        raise Problem("Use the server's HTTPS address, such as https://parts.example.com", "invalid_server")
    return value


class Client:
    def __init__(self, origin, token=None, via="cli"):
        self.origin = check_origin(origin)
        headers = {"User-Agent": f"partrun/{__version__}", "X-PartRun-Client": via}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        # A redirect could carry the token to another host.
        self.http = httpx.Client(headers=headers, timeout=15, follow_redirects=False)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.http.close()

    def call(self, method, path, body=None, *, retry=False, timeout=None):
        """`retry` is only for requests the server applies once: reads, and commands carrying an ID."""
        for attempt in range(3 if retry else 1):
            if attempt:
                time.sleep(attempt)
            try:
                response = self.http.request(method, f"{self.origin}/{path}", json=body,
                                             timeout=timeout or self.http.timeout)
            except httpx.HTTPError as error:
                failure = error
                continue
            return self.read(response)
        raise Problem(f"Can't reach {self.origin}. Check the connection and try again.", "offline") from failure

    @staticmethod
    def read(response):
        if response.status_code == 204:
            return None
        try:
            data = response.json()
        except ValueError:
            data = None
        if response.is_success and data is not None:
            return data
        detail = data.get("detail") if isinstance(data, dict) else None
        if detail == "invalid_request" and data.get("errors"):
            where = "; ".join(f"{e['at']}: {e['problem']}" for e in data["errors"])
            raise Problem(f"The server didn't accept these values. {where}", detail)
        if isinstance(detail, dict):
            if detail.get("code") == "unknown_part":
                raise Problem("These parts aren't in the catalog or in a proposal: " + ", ".join(detail["parts"]),
                              "unknown_part")
            detail = detail.get("code")
        if response.status_code == 401 and detail not in ("invalid_key", "invalid_code"):
            raise Problem(f"This computer's access has expired or was revoked. {CONNECT}", "signed_out")
        if detail in ("Not Found", "Method Not Allowed"):
            raise Problem("This server doesn't support the PartRun CLI yet. Update the server first.", "old_server")
        if detail in MESSAGES:
            raise Problem(MESSAGES[detail], detail)
        raise Problem(f"The server returned an error (HTTP {response.status_code}).", "server_error")

    def upload(self, path, data):
        """A raw body, such as a model bundle. Safe to repeat: the same bytes replace themselves."""
        for attempt in range(3):
            if attempt:
                time.sleep(attempt)
            try:
                response = self.http.put(f"{self.origin}/{path}", content=data, timeout=120,
                                         headers={"Content-Type": "application/octet-stream"})
            except httpx.HTTPError as error:
                failure = error
                continue
            try:
                body = response.json()
            except ValueError:
                body = None
            detail = body.get("detail") if isinstance(body, dict) else None
            full = isinstance(detail, dict) and detail.get("code") == "storage_full"
            if response.status_code == 413 and not full:
                raise Problem("The server refused the bundle as too large.", "too_large")
            if isinstance(detail, dict) and detail.get("code") == "invalid_bundle":
                raise Problem(f"The server refused the bundle: {detail.get('reason')}.", "invalid_bundle")
            return self.read(response)
        raise Problem(f"Can't reach {self.origin}. Check the connection and try again.", "offline") from failure

    def download(self, path):
        """Raw bytes, such as a model bundle."""
        for attempt in range(3):
            if attempt:
                time.sleep(attempt)
            try:
                response = self.http.get(f"{self.origin}/{path}", timeout=120)
            except httpx.HTTPError as error:
                failure = error
                continue
            return response.content if response.is_success else self.read(response)
        raise Problem(f"Can't reach {self.origin}. Check the connection and try again.", "offline") from failure

    def get(self, path):
        return self.call("GET", path, retry=True)

    def command(self, body):
        """The ID in `body` makes a repeat harmless."""
        return self.call("POST", "v1/commands", body, retry=True)


def credentials_path():
    return Path(typer.get_app_dir("partrun")) / "credentials.json"


def load_credentials():
    """Environment variables win, so containers and CI need no file."""
    if token := os.environ.get("PARTRUN_TOKEN"):
        return {"server": os.environ.get("PARTRUN_SERVER", HOSTED), "token": token}
    return saved_credentials()


def saved_credentials():
    try:
        saved = json.loads(credentials_path().read_text())
        return {"server": saved["server"], "token": saved["token"]}
    except FileNotFoundError:
        return None
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise Problem(f"Can't read {credentials_path()}. Run: partrun login", "signed_out") from error


def save_credentials(server, token):
    path = credentials_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    scratch = path.with_name(f".{path.name}.{os.getpid()}")
    try:
        with open(os.open(scratch, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
            json.dump({"server": server, "token": token}, file)
        os.replace(scratch, path)
    finally:
        scratch.unlink(missing_ok=True)
    return path


def connect(via="cli"):
    saved = load_credentials()
    if not saved:
        raise Problem(f"This computer isn't connected. {CONNECT}", "signed_out")
    return Client(saved["server"], saved["token"], via)
