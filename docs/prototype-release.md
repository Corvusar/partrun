# Native prototype · 14 December 2026

The prototype supports account creation and recovery, hosted or self-hosted server selection, a cross-project shopping list, and recording purchases offline. The iPhone caches data and queues purchases in SQLite. FastAPI and PostgreSQL handle workspace data and credentials. New accounts start empty. The app includes offline BOM editing, inventory and partial deliveries. Live engineering agents and the full Expedition workflow remain roadmap items.

## Account access

On the first screen choose **PartRun server** or **Self-hosted**, then create an account or recover it using the private key you saved. The key belongs to the server that created it. Copy the key into a password manager, or show its QR to transfer it. To read a saved QR on this prototype, use **Read QR from Photos**. The QR contains the recovery key itself and no connection URL.

PartRun mints 32 random bytes for the secret. The UUID segment locates the account. The server checks the secret's SHA-256 digest and exchanges the recovery key for a separate, revocable 30-day session token. It stores session digests and the phone uses Keychain when the container supports it. If Keychain access fails, the session is available until the process exits. There is no email reset. Keep a copy of the recovery key before leaving the creation screen. [OWASP session management guidance](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html)

A mnemonic can represent cryptographically generated entropy, but a phrase chosen by a person is usually easier to guess. It would add a wordlist, checksum and entry validation to this flow. A UUID alone is an identifier in this design. Use the generated secret and QR for the first release. For routine device pairing, the next version can issue a short-lived, one-time QR from a signed-in device, keeping the permanent recovery key in storage.

### Replacing the recovery key

If someone else may have seen the key, choose **Settings → Replace recovery key**. The account and its data stay.

1. Enter the current key, so an unlocked phone alone isn’t enough to lock the owner out.
2. Save the new key. The old one still works, and the new one can’t sign in yet.
3. Enter the new key from where you saved it. Only now does it replace the old one.

In the same transaction the server ends every app session, computer, paired workstation and unused code. Running turns stop, waiting messages are cancelled and threads are unbound, as when one workstation is revoked. The iPhone that did it gets a new session. Other phones are signed out the next time they sync. Purchases and edits they hadn’t sent stay on them, and go out after signing in with the new key. Afterwards the app lists the computers to connect again and says to delete old copies of the key.

| Route | Does |
| --- | --- |
| `POST /v1/recovery` `{key}` | Checks the current key and returns a new `recoveryKey`. Stores its digest for 30 minutes. Asking again replaces it. A wrong key gets `422 wrong_key`. |
| `POST /v1/recovery/confirm` `{key}` | Takes the new key back and swaps it. Returns a new `token` and the names of the `computers` that lost access. `422 wrong_key` can be corrected; `409 change_expired` means start again. |

Both need an engineer’s session and count toward the same limit as signing in. An agent token gets 403.

- **Requests already under way.** Everything that hands out access (signing in, codes, connecting, pairing, collecting messages) first locks the account and checks its own access again. A request that was let in just before the change can’t leave a new way in just after it.
- **A lost answer.** If the reply to the second request never arrives, the app tries the new key. If that works, the change went through and the app carries on. If it can’t tell, it says to keep both keys. Syncing waits until this is settled, so a session that has just ended doesn’t sign the iPhone out.

Not covered: someone who already has the key can replace it first. A delayed reset or a second factor would need its own design.

## Build and try on iPhone

Build the device IPA on the Mac with `tools/ios.sh ipa`. It produces `.build/ios/PartRun.ipa`, an unsigned arm64 iOS 18+ app package. Import it with **+** in LiveContainer. The simulator build remains available with `tools/ios.sh build`. [LiveContainer project and import instructions](https://github.com/LiveContainer/LiveContainer)

Create an account and save its recovery key. It starts empty, so add a project and a part in **Projects**, then open **Run**. A part needed by several projects appears there once. Tap its number to record what you bought. Undo is available for a few seconds before the purchase is sent. To exercise the outbox, enable **Pause network sync** in Settings, record a purchase, then resume sync. The Run view reflects the local receipt immediately and reconciles with the server on reconnect.

## Projects and inventory

1. Open **Projects** and tap **+**. Create a project, open it, then tap **Add part**. Pick a catalog part to share it across projects or enter a new mechanical or electronic part. Use the source field for a drawing, PCB reference or supplier link.
2. Tap the number beside a part to change a quantity or source, or remove a line. Project creation and BOM edits work offline after the initial workspace sync. The iPhone persists these actions with the account. When another device edits the same line, compare the draft and current values in Projects before reapplying or discarding. Later actions wait for that decision.
3. Use the project’s share button to export its visible BOM as UTF-8 CSV, including local edits. Sync first for a confirmed revision. Import is outside this iteration.
4. Tap a part, then **Stock and orders**. **Add stock** creates unreserved stock. Once synced, use **Allocate** on the receipt to choose a project and confirm the quantity. The available balance falls as the reserved balance rises.
5. **Record order** tracks an order placed separately. No supplier is contacted. Choose **Receive** to enter what arrived. A delivery of three against five leaves two incoming. **Cancel remainder** only closes the unreceived amount.
6. For an incorrect receipt, choose **Reverse receipt**, give a reason and confirm. Enter the corrected receipt separately. Stock actions wait for earlier queued changes to sync, and balances update on server confirmation.

These screens need a server updated for PR-07.

## Hosted deployment

The hosted server is [partrun.corvusar.com](https://partrun.corvusar.com/health). `tools/deploy-linux.sh` installs a committed version as a versioned release under `/opt/partrun/releases`, on a Linux host that already runs PostgreSQL. A dedicated service user connects to its own database over a local socket. The API listens on loopback. Caddy provides HTTPS and request-body limits ([deploy/part-run.caddy](../deploy/part-run.caddy)): 8 KB for most routes, 2 MB for commands and bridge events (build plans, long agent replies), 3 MB for a message with a photo and 16 MB for a model bundle. The script doesn't install it. Copy its block into `/etc/caddy/Caddyfile`, run `caddy validate` and reload. Keep the server URL stable while accounts are in use.

```sh
tools/deploy-linux.sh
python3 tools/check-api.py "$DISPOSABLE_HTTPS_ORIGIN"
```

The second command creates disposable test accounts and checks login, recovery, a replaced key, revocation, isolation and idempotent purchase replay. Use it on a development deployment started with `PARTRUN_SAMPLE_DATA=1`. [Ledger fixtures](ledger-api.md#tests) run against a disposable database instead.

## Self-host

Run `docker compose up -d --build` with private, randomly generated values for `PARTRUN_POSTGRES_ADMIN_PASSWORD` and a separate URL-safe `PARTRUN_DB_PASSWORD` in the deployment environment. Compose gives the app its own database role and exposes the API on the host at `127.0.0.1:18771`. Route a trusted HTTPS hostname through an ingress you control to that loopback address, then verify that `GET /health` returns API version 1. Enter the HTTPS base URL under **Self-hosted** before creating or recovering the account. Set request-body limits in the ingress, as [deploy/part-run.caddy](../deploy/part-run.caddy) does: the API leaves them to it. Anyone who can reach the server can create an account. Once you have yours, set `PARTRUN_SIGNUP=closed` and start the server again: existing accounts and recovery keys keep working. Back up the PostgreSQL volume or database. Accounts and recovery keys are scoped to their original servers. [Caddy HTTPS](https://caddyserver.com/docs/automatic-https)

| Setting | Default | Limits |
| --- | --- | --- |
| `PARTRUN_SIGNUP` | `open` | `closed` refuses new accounts |
| `PARTRUN_ACCOUNTS_PER_DEVICE` | 2 | New accounts a day per iPhone |
| `PARTRUN_ACCOUNTS_PER_DAY` | 500 | New accounts a day on the whole server |
| `PARTRUN_MODEL_STORAGE_MB` | 100 | 3D models one account may keep on the server ([how it makes room](ledger-api.md#model-storage)) |

The app makes a random identifier for the iPhone and keeps it in the Keychain, where it usually survives reinstalling. It sends it only when it creates an account, and the server refuses to create one without it. The server stores only its hash, and deletes that after a day, when the next account is created. A script can make up identifiers, so the limit on the whole server is the one that holds against abuse. Network addresses don’t count toward either limit, because homes, offices and mobile networks share them. An account can also write at most 25 MB of records a day; models don't count toward that.

If you change the server and let other people use it, the [AGPL](../LICENSE) asks you to offer them your version's source. Set `PARTRUN_SOURCE_URL` to where it is. The server reports it at `/health`, and the app links to it under **Settings → About PartRun**.
