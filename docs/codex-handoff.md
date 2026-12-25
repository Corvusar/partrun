# PR-02 · Linux desktop handoff · 14 December 2026

**Decision.** Support saved-thread continuation with one writer. A separate stdio process cannot assume it can join a desktop turn. PR-08 must handle ownership explicitly before sending a field message.

## Observed on this workstation

CachyOS x86_64, bundled Codex Desktop App Server **0.177.3**, local stdio, GPT-6 Luna at low effort. The desktop created one disposable chat in the PartRun checkout. The client used the [App Server protocol](https://learn.chatgpt.com/docs/app-server) and types from the bundled `app-server generate-ts`. No public listener, phone relay or new API credentials were involved.

| Check | Evidence |
| --- | --- |
| Origin and scope | The desktop seeded BRG-7249 and received READY. A fresh process used `initialize`, `initialized`, `thread/read` and `thread/turns/list`. The ID, checkout and completed turn matched. The API source label was `vscode` even for this desktop chat. |
| Ownership | Desktop showed idle. Stdio showed `notLoaded`, also observed on the active project chat via metadata only. Two attempts to resume the idle fixture returned -32600 with an active writer. The default proxy socket was unavailable. Neither local status established global availability. |
| Release and resume | Only on the disposable fixture, desktop archive followed by `thread/unarchive` released ownership. `thread/resume` returned the original ID with read-only sandbox and untrusted command policy. No fork. Archive was a lab workaround, never an automatic production action. |
| Text and image | `turn/start` sent a text question and an inline synthetic PNG. The answer recovered BRG-7249 from prior context and identified a blue circle. Desktop history showed both input types and the answer. Duration 3.135 s. The answer mentioned a command but no command event occurred. |
| Restart and confirmation | After the bridge process exited, a fresh process read both turns and resumed the same ID. A harmless Python print request triggered `item/commandExecution/requestApproval`. The client replied with the matching request ID and `{"decision":"decline"}`. Both the command item and desktop showed declined. The answer was DENIED. Duration 4.214 s. |
| Reconciliation | Another fresh process and the desktop independently read three completed turns in order, with one image turn and one declined command. The desktop archived the fixture. This tested App Server restart only. Full workstation reboot and interrupted in-flight delivery remain field tests. |

## Relay rules for PR-08

1. Bind the approved workstation, canonical checkout and thread ID. Require exclusive handoff. For a busy writer, keep the message queued and show “Waiting for current turn”. Ask the operator to release ownership if it persists. Never kill a desktop process, auto-archive, or silently fork.
2. Waiting costs the remaining turn time plus release and reconnect time. Desktop ownership can persist indefinitely while idle. The [documented 60-second default](https://learn.chatgpt.com/docs/app-server#unsubscribe-from-a-thread) starts after the last subscriber leaves. It is no delivery deadline. No cross-process steering was established. Reserve `turn/steer` for a verified shared runtime with the expected active turn ID.
3. Persist the command ID before dispatch. After disconnect, reconcile the exact thread and turn against saved history. If delivery is ambiguous, show “Checking delivery” and require resolution before retrying. Never infer execution or consent from assistant prose.
4. Scope approval responses to the current connection, thread, turn, item and request. Expire them on disconnect. The probe only declined a request. Mobile approval delivery belongs to PR-09.

## Confirmed in PR-08

On 15 December 2026, also on 0.177.3: `clientUserMessageId` on `turn/start` is saved as the user message's `clientId`. `clientTurnId` stays null. After `thread/unsubscribe` the relay's process held the thread for about 70 seconds. Stopping that App Server released it within two seconds. See the [relay](relay.md).

For a repeat, use a fresh, explicitly authorized test chat with a new part number and a synthetic shape. Verify the project path and initial marker before sending anything. Use only the fixture for the release step, decline all requests, compare both histories and archive it. Do not commit transcripts, session IDs or credentials.
