# CLI, MCP and agent skill

The [`partrun` package](../cli/README.md) gives a terminal or an AI agent the same workspace as the iPhone. It reads projects, demand and stock, creates projects, previews a change, and proposes it. The engineer applies proposals.

## Who can do what

| Identity | How it signs in | Can do |
| --- | --- | --- |
| Engineer | Recovery key, exchanged for a 30-day session | Everything |
| Agent | Token made by `partrun login CODE`, valid for 90 days | Read, `project`, `propose`, `proposeLine`, `setBuildPlan`, `setPrice`, `tagPart` |

The server enforces this. An agent token gets `403 engineer_required` for every other command, for purchases and for managing tokens. `partrun login` saves only the agent token, in a file that only the user can read. With the recovery key instead of a code, it ends its engineer session first. `apply`, `reject` and `agents` ask for the recovery key each time and only run in a terminal. A new project is empty and changes nothing that is bought or in stock, so an agent can create one without approval; renaming and deleting stay with the engineer. An agent with full shell access on the workstation therefore has nothing saved that can approve a change.

[Replacing the recovery key](prototype-release.md#replacing-the-recovery-key) in the app ends every agent token and unused code. The next command says to connect again.

Agent tokens have their own table. A server rolled back to an earlier release doesn't know them and refuses them.

Every event names its authenticated `actor`. For an agent that is the token's ID and name. `via` (`ios`, `cli` or `mcp`), `agentRef` and `source` are what the caller claims.

## Connecting a computer

A computer is one row in `agents`: the token its CLI and agents share.

1. The engineer asks for a code: `POST /v1/computers/code`, from the app's Computers page. It works once, for ten minutes. An account can have five waiting.
2. `partrun login CODE` exchanges it with `POST /v1/computers`. Guessing is limited to ten codes a minute per address, counted together with `bridge pair`.
3. It shows the workspace's project names and asks before it saves anything. `--yes` skips the question. Declining revokes the new token.

Someone else's code would make this computer write to their workspace. So `--yes` never moves a computer that is already connected elsewhere, and the skill tells agents to use only a code the user gives them.

Connecting again sends the computer's last token as `previous`, even an expired one. If the account is the same, its entry is renewed and keeps its messages setting and project threads.

| Route | Who | Does |
| --- | --- | --- |
| `POST /v1/computers/code` | Engineer | A code that connects one computer |
| `POST /v1/computers` | Code | `{code, name, previous?}` for a token and the project names |
| `GET /v1/computers` | Engineer | Each computer with `seen`, `expires`, `access`, `messages`, `hostID` and `online` |
| `PATCH /v1/computers/{id}` | Engineer | `{messages}` turns messages on or off. Off revokes only the [relay token](relay.md#credentials). |
| `DELETE /v1/computers/{id}` | Engineer | Disconnect: revokes both tokens and unbinds its threads |
| `POST /v1/computers/messages` | Agent token | Collects the relay token, once, while messages are on |

## How a change is planned

`diff`, `propose` and the MCP tools share [one planner](../cli/src/partrun/workspace.py). It compares the total wanted with approved demand and turns each difference into one proposal against the line's current revision. It stops if a part number is ambiguous, if a known part number comes with different details, or if the file was exported at an older revision. Running `propose` again skips proposals that are still waiting.

The CSV has the same columns as the iPhone's export. For a new part it also takes `price`, `currency`, `price_url` and `tags`, separated by semicolons.

Proposals can be reviewed in the terminal or on the iPhone.

## Prices and tags

An estimate is what one piece costs now. `price` and the MCP tool `set_prices` record it, with the product page and, from the server, the time and the author. The skill tells agents to open the live product page, never to copy a price from a search result or a cached copy, and to leave the price blank when they can't read the page. An estimate changes nothing that is bought or on the BOM, so it needs no approval. Only the engineer can clear one or say what a purchase cost.

`cost` and `project_cost` total a project the way the iPhone does: payments where there are any, estimates for the rest, one total per currency, and a list of parts with neither. A printed part counts only once it has a price.

`tag` and `tag_parts` add tags, and take off tags an agent added. `stock --tag`, `--category` and `--free` find parts by them.

## Printed parts to reuse

A printed part on the shelf can serve another project. `stock --category printed --free` lists them, `model export` saves a mesh from an uploaded model as STL with its size, and the agent compares it with its own CAD. It then either proposes the part as it is, or says what it would change. `missing --printed` lists what is left to print.

## Build plans

`build show`, `build diff` and `build set`, and the MCP tools `get_build_plan`, `preview_build_plan` and `set_build_plan`, read and replace a project's [build plan](ledger-api.md#build-plans). Before anything is sent, the planner turns part numbers into part IDs. A number can name a catalog part or a new part in an open proposal, because approval gives that part the proposal's ID. The planner then compares the production plates' counts with the project's BOM and proposals. It also lists printed parts on no plate, and any whose material, nozzle or settings nobody gave. `diff` and `propose` give the same warning for a printed part. It never blocks: the agent leaves out what the repository doesn't say and tells the engineer. `set` sends the revision it just read, unless `--base-revision` names the one the agent read earlier. If the server refuses a value, the message names the field, such as `plates.0.nozzle`, without echoing the value.

## Models

`model pack` turns STL files, or an assembly JSON that places them, into a [model bundle](ledger-api.md#model-bundles), and `model push` packs and uploads one for a project. Meshes are welded, quantised to 16 bits over each mesh's box, and stored once however many copies the assembly places. One robot's 26 meshes go from 6.9 MB of STL to 1.2 MB, or 1.0 MB gzipped. Binary and ASCII STL both work. An assembly lists `instances`, each with `mesh` (an STL path relative to the file), optional `name`, `part`, `kind`, `shell`, `explode`, and either `transform` (12 numbers) or `translate` with `rotate` (degrees about X, then Y, then Z).

`partrun storage` shows the [space models take on the server](ledger-api.md#model-storage) and which ones an iPhone has saved. `model delete` drops the server's copy of one, and `model push` puts it back from the original files. An agent can't delete a copy no iPhone has saved, because it may be the last. The engineer can, in the app. The MCP tools are `model_storage` and `delete_model`.

## Workstation relay

`hosts`, `ask` and `thread` are the engineer's side of the [workstation relay](relay.md) and need the recovery key. The `bridge` commands run on the workstation with their own host token. An agent token can collect that host token once, only while the engineer has messages turned on for the computer.

## Skill

[SKILL.md](../cli/src/partrun/skill/SKILL.md) ships inside the package and follows the [Agent Skills](https://agentskills.io/specification) format. `partrun skill --install claude` and `partrun skill --install agents` put it where Claude Code, Codex and others look for skills. Edit the copy in the package, then install again.

## Tests

```sh
pip install -r server/requirements.txt -e 'cli[mcp]' pytest
python -m pytest cli/tests
DATABASE_URL=postgresql:///partrun_test_cli python tools/check-cli.py    # empty, disposable database
DATABASE_URL=postgresql:///partrun_test_relay python tools/check-relay.py
```

`tools/check-cli.py` runs the real command in a terminal and the MCP server over stdio. It sends every command type with an agent token and fails if a new type isn't covered.

## Release

The server must be updated before the CLI can sign in.

Releases go to [PyPI](https://pypi.org/project/partrun/) from `.github/workflows/cli.yml` through a trusted publisher (environment `pypi`). The CLI is licensed under Apache-2.0 ([cli/LICENSE](../cli/LICENSE)). The rest of the repository is licensed under the AGPL, version 3 or later ([LICENSE](../LICENSE)).

Each later release: set the version, commit, and push a matching `cli-vX.Y.Z` tag. The workflow refuses a tag that doesn't match the package version.
