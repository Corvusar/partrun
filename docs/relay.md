# Workstation relay

PR-08 lets the engineer message the Codex thread that works on a project, from away from the desk. A small relay on the workstation carries each message to the thread and reports progress back. Project files, commands and their output stay on the workstation. The iPhone screens for this belong to PR-09. Until then the engineer uses `partrun ask` and `partrun thread`.

```mermaid
flowchart LR
    Engineer["Engineer: phone or partrun ask"] -->|"POST /v1/messages"| API["Workspace API"]
    Relay["partrun bridge run"] -->|"Long poll over HTTPS, outbound only"| API
    Relay -->|"stdio"| AppServer["codex app-server, started by the relay"]
    AppServer --> Thread["The bound thread, in an allowed checkout"]
```

## Set up a workstation

Connect the computer and turn on **Messages** for it in the app, in the **Agent** tab or under **Settings → Computers**. The first `bridge` command then collects its relay token. There is no second code.

```sh
partrun login K7M4-QX9P                 # the code from the app; see the CLI guide
partrun bridge allow ~/src/rover        # the only folders the relay may work in
partrun bridge bind "Robot V2" --checkout ~/src/rover            # lists the checkout's Codex threads
partrun bridge bind "Robot V2" --checkout ~/src/rover --thread 01a2…
partrun bridge run                      # keep it running, for example as a systemd user service
```

Turning Messages off in the app revokes the relay token and unbinds the computer's threads. Its access to the BOM stays. Turning them on again lets it collect a new token; its allowed checkouts are kept, and its threads need binding again. Disconnecting the computer ends both.

`partrun hosts` lists workstations, whether each is online, and what it is bound to. `partrun hosts --revoke ID` turns one off. `partrun bridge unpair` does it from the workstation itself. None of these needs a restart: a running relay stops within seconds, interrupting any turn it started.

`partrun hosts --pair` and `partrun bridge pair CODE` still set up a computer for messages alone. A code for one purpose doesn't work for the other.

## Credentials

| Credential | Lives | Can do |
| --- | --- | --- |
| Code | Shown once to the engineer | Connect one computer, or pair one host, once, within ten minutes. 40 bits, rate limited. |
| Host token | `bridge.json`, mode 0600, in the CLI's config folder | Only the `/v1/bridge` routes for its own bindings. It can't read the BOM, stock or other projects' messages, and it can't send messages. |
| Engineer session | The app, or the recovery key as for `apply` | Turn messages on and off, revoke, send, cancel and resend |

[Replacing the recovery key](prototype-release.md#replacing-the-recovery-key) revokes every host at once, the same way as revoking one: running turns stop, waiting messages are cancelled and threads are unbound.

Agent tokens from `partrun login` can't send messages, so an agent can't instruct another agent through the relay. An agent token can't turn messages on either. While the engineer has them on, it can collect the host token once. A second attempt gets `409 messages_collected`, so another program holding a copy of the agent token can't get one unnoticed. Host tokens live in their own table, and a server rolled back to an older release ignores them.

## Binding

A binding joins one project to one thread on one workstation. The relay checks, before every message, that the thread still exists and that its working folder is the bound checkout and is still on the allowlist. A project has at most one binding. Binding it to another thread cancels messages queued for the old one, so a message never reaches a thread it wasn't written for. Another workstation can't take a bound project until the engineer revokes or unbinds the first.

## A message's states

| State | Meaning |
| --- | --- |
| `queued` | On the server. The relay isn't running or hasn't polled yet. |
| `delivered` | In the relay's journal. |
| `waiting` | Another process, usually the Codex desktop app, holds the thread. The relay retries every 15 seconds and never forces it. Closing or switching away from the chat releases it. |
| `sending` | The server granted the relay the right to send. |
| `running` | Codex started the turn. The turn ID is recorded. |
| `uncertain` | The relay can't confirm that Codex received it. Only the engineer can resend or cancel it. |
| `completed`, `failed`, `interrupted`, `cancelled` | Final |

The server refuses any step backwards and any step from a stale attempt. The engineer can cancel a message until the relay claims it. Claiming and cancelling lock the same row, so exactly one of them wins.

## No second turn

1. The relay writes `sending` to its SQLite journal before `turn/start`, and sets `clientUserMessageId` to `partrun-<message>-<attempt>`. Codex stores that on the turn's user message.
2. If the relay or Codex stops mid-send, the relay reads the thread's history on restart. If it finds the ID, it reports that turn's outcome and replies, and doesn't send again. If it doesn't find it, the message becomes `uncertain`.
3. Resending increases the attempt and so the ID. Codex never sees one ID twice, and the history shows which attempt ran.
4. Each report has its own ID, so repeating one after a dropped connection is harmless. Reports wait in the journal while the server is out of reach and go out in order.

## What the phone sees

The agent's messages, and for other work only its kind and outcome: “ran a command”, “changed files (2)”. Output never leaves the workstation. The iPhone keeps the last 1,000 transcript events and polls every 3 seconds while a conversation is open.

A message written for one thread carries its `bindingID`. If the project has moved to another thread by the time an offline iPhone sends it, the server answers `409 binding_changed` and the message waits on the iPhone until the engineer sends it to the new thread or deletes it.

## Questions and approvals

When Codex asks a question, wants to run a command or wants to change files, the relay forwards the request and holds the turn. The phone shows the question and its options, or the command line, folder and file names, since the engineer has to see what they allow. Each request expires after 10 minutes (`PARTRUN_BRIDGE_ASK_SECONDS`). The relay polls for an answer every 1.5 seconds.

| Request | Engineer's choices | Codex gets |
| --- | --- | --- |
| Question | An option or typed answer per question, or “I need to check” | The answers, or a note that the engineer will check and the agent should go on without them |
| Command or file change | Allow once, or Decline | Accept for this request only, or decline. Never “accept for session”. |

A request is `open`, then `answered` once the engineer replies, then `applied` once the relay has passed it on, or `expired`. An answer that arrives after expiry is refused with `409 request_expired`, and the server records the expiry at that moment. When a turn ends, its unanswered requests expire. Requests for secrets, extra permissions or MCP input are declined on the workstation and never shown.

## Photos

A message can carry one JPEG up to 2 MB. The iPhone re-encodes it at most 1600 pixels on the long side, which drops camera metadata. The server also strips APP1 to APP15 and comment segments and keeps the colour profile. The relay downloads the photo into its own folder with owner-only permissions, passes it to Codex as a local image, and deletes it after the turn. The server deletes it once the message reaches a final state.

## Releasing the thread

The relay runs its own `codex app-server`. It never attaches to the desktop's, and never archives or forks a thread. After each turn it unsubscribes and, once it has nothing else to do, stops its App Server. Unsubscribing alone leaves the thread held for about a minute. Stopping the App Server releases it at once, so the desktop can continue the conversation.

## API

| Route | Who | Does |
| --- | --- | --- |
| `POST /v1/pairings` | Engineer | A pairing code. At most five waiting per account. |
| `GET /v1/hosts`, `DELETE /v1/hosts/{id}` | Engineer | List with bindings and `online` (seen in the last 60 s), or revoke |
| `DELETE /v1/bindings/{id}` | Engineer | Unbind. Unstarted messages are cancelled. |
| `POST /v1/messages` | Engineer | Queue `{id, projectID, text, photo?, bindingID?}`. Repeating an ID is harmless. At most 20 open per binding. |
| `GET /v1/messages?project=` | Engineer | The last 50 messages and their states |
| `POST /v1/messages/{id}/cancel`, `/resend` | Engineer | Cancel an unstarted or uncertain message, or resend an uncertain one |
| `POST /v1/requests/{id}` | Engineer | Answer a question or approval: `{decision}` (`accept`, `decline`, `later`) or `{answers: {questionID: [text]}}` |
| `GET /v1/relay?after=` | Engineer | Transcript events in order: `message`, `status`, `agent`, `activity`, `request`, `resolution`. Without `after`, the current cursor. |
| `POST /v1/bridge/pair` | Code | Exchange the code for a host token |
| `GET /v1/bridge/inbox?wait=` | Host | Bindings, open messages and answered requests. Holds up to 25 s until one arrives. One at a time per host: a newer request ends the older one with `429`. |
| `GET /v1/bridge/messages/{id}/photo` | Host | The message's photo, metadata removed |
| `POST /v1/bridge/events` | Host | Up to 50 reports. Each gets its own `ok` or code. |
| `GET /v1/bridge/projects`, `POST /v1/bridge/bindings`, `DELETE /v1/bridge/bindings/{id}`, `DELETE /v1/bridge/host` | Host | Bind, unbind, unpair |

## Limits

- One message at a time per workstation. Messages for other projects wait for the current turn.
- A turn still running in another process after a relay restart is checked every 15 seconds until it ends.
- Codex only. The binding records the agent, so a Claude Code adapter can be added without changing the server.
- Long polling instead of a WebSocket. Both are outbound TLS from the workstation, and the poll needs nothing beyond the HTTPS proxy already in front of the API.

## Tests

```sh
DATABASE_URL=postgresql:///partrun_test_relay python tools/check-relay.py   # empty, disposable database
```

[tools/check-relay.py](../tools/check-relay.py) drives the real CLI and relay against the API. [tools/fake-codex.py](../tools/fake-codex.py) plays the App Server, so the suite costs no Codex usage. It covers pairing, scope, binding, a busy writer, cancellation, Codex dying before and after it records the turn, a relay killed mid-turn, a lost journal, a dropped server connection, a thread that moved, rebinding, revocation, a connected computer’s messages switched on, collected once, renewed, switched off and disconnected, questions, “I need to check”, allowing and declining approvals, expiry, photos with their metadata removed, a changed binding, and deleting a bound project.

On 15 December 2026 the relay ran against Codex App Server 0.177.3 on this workstation, with a disposable thread in a scratch folder. A second process resuming a held thread got “already has an active writer” (-32600). Two short turns completed and streamed their replies. The history kept the client ID on the user message, where the relay looks for it. After unsubscribing, the thread stayed held for about 70 seconds. When the relay stopped its App Server it was free within two seconds. The thread was then archived.
