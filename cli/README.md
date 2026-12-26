# partrun

Read your PartRun projects, stock and shopping list from a terminal, and let an AI agent set up projects and propose BOM changes for you to review.

You need:

- **Python 3.11 or later.**
- **A PartRun client, to create your account and record purchases.** Currently that is the app for iOS and iPadOS.

## Install

```sh
pip install partrun
```

It is safe to add to an environment you already use. The package is pure Python and runs nothing at install. It has three direct dependencies, `httpx`, `pydantic` 2 and `typer`, each with a wide version range. The one conflict to expect is a project that still needs `pydantic` 1.

To have the command everywhere on your computer, use [pipx](https://pipx.pypa.io). It is also the way in when `pip` answers `externally-managed-environment`, as it does on many Linux systems and with Homebrew's Python:

```sh
pipx install partrun
```

An agent that can run terminal commands needs nothing more. For one that connects through MCP instead, install the [`mcp` extra](#mcp).

## Connect

In the PartRun app, open **Settings → Computers → Connect a computer**. It shows a command with a code that works once, for ten minutes:

```sh
partrun login K7M4-QX9P
partrun login K7M4-QX9P --server https://parts.example.com  # your own server
```

It shows which workspace the code belongs to and asks before it connects. An agent can do this for you: give it the code, and it adds `--yes`.

The computer keeps only a token that can read, propose, create projects, and record prices and tags, valid for 90 days. Connecting it again renews that. Anything that changes the approved BOM needs you, so an agent on this computer can't apply its own proposals. You can disconnect the computer in the app, or with `partrun logout`. Replacing the recovery key in the app disconnects every computer.

Without the app at hand, `partrun login` asks for your recovery key instead. The key is never saved.

## Use

| Command | What it does |
| --- | --- |
| `partrun projects` | Projects and how many parts each still has to buy |
| `partrun projects create NAME` | Create an empty project |
| `partrun bom PROJECT` | What a project needs and how much is covered. `--csv` exports it. |
| `partrun missing` | What is left to buy, one row per part. `--printed` lists what is left to print. |
| `partrun stock [QUERY]` | Search the catalog, with stock on hand, free, on order and already installed. Narrow it with `--category`, `--tag` and `--free`. |
| `partrun cost PROJECT` | What a project has cost, what the rest should cost, and which parts have no price |
| `partrun price PART AMOUNT CURRENCY` | Record what one piece costs now, with `--url` for the product page |
| `partrun tag PART TAG…` | Tag a part. `--remove TAG` takes one off. |
| `partrun diff PROJECT …` | Preview a change |
| `partrun propose PROJECT …` | Send a change for review |
| `partrun proposals` | What is waiting for review |
| `partrun apply [ID]…` | Review and apply proposals. Asks for your recovery key. |
| `partrun reject [ID]…` | Dismiss proposals. Asks for your recovery key. |
| `partrun build show PROJECT` | The project's print and build plan: plates, print settings, assembly steps |
| `partrun build diff PROJECT FILE` | Check a plan in JSON and compare its plates with the BOM |
| `partrun build set PROJECT FILE` | Replace the plan. It shows on the phone at once. |
| `partrun model pack FILES` | Pack STLs, or an assembly JSON that places them, into a model bundle |
| `partrun model push PROJECT FILES` | Replace the project's 3D model on the phone |
| `partrun model export PROJECT [MESH] -o FILE` | List a model's meshes with their sizes, or save one as STL |
| `partrun model delete PROJECT` | Delete the server's copy of a model an iPhone has saved |
| `partrun storage` | Space 3D models take on the server, and which ones an iPhone has |
| `partrun activity` | Recent changes and who made them |
| `partrun agents` | List connected computers, or disconnect one with `--revoke ID`. Asks for your recovery key. |
| `partrun hosts` | Computers with messages on, and the threads they relay to. `--revoke ID` turns one off. Asks for your recovery key. |
| `partrun ask PROJECT "…"` | Send a message to the agent thread bound to a project, and follow the reply. Asks for your recovery key. |
| `partrun thread PROJECT` | Messages and replies, with `--resend ID` or `--cancel ID`. Asks for your recovery key. |

`diff` and `propose` take one part, or a CSV:

```sh
partrun diff "Robot V2" --part 608-2RS --quantity 6
partrun bom "Robot V2" --csv > bom.csv    # edit it, then
partrun propose "Robot V2" --file bom.csv
```

Read commands and `propose` accept `--json`.

## Relay to a Codex thread

Connect the computer where Codex works on your project, and turn on **Messages** for it in the app under **Settings → Computers**. They are off until you do, because messages can start work on that computer. Then, on it:

```sh
partrun bridge allow ~/src/rover
partrun bridge bind "Robot V2" --checkout ~/src/rover --thread THREAD_ID
partrun bridge run
```

Messages then reach that thread, and replies come back. Your files and command output stay on the computer. When Codex has a question, or asks to run a command or change a file, you answer from the phone. Without an answer within 10 minutes, the request expires and is declined.

## Teach your agent

```sh
partrun skill --install claude    # Claude Code
partrun skill --install agents    # Codex and other agents that read .agents/skills
```

Add `--here` to install it for one project only. `partrun skill` prints it, so you can paste it into any other agent.

Then ask it to “move this project to PartRun”. It creates the project and proposes the parts, and you approve them.

## MCP

The MCP server needs one extra:

```sh
pip install 'partrun[mcp]'
pipx install --force 'partrun[mcp]'    # if you use pipx; --force replaces a plain install
```

Then add it to your agent:

```sh
claude mcp add partrun -- partrun mcp
codex mcp add partrun -- partrun mcp
```

If `partrun` is in a virtual environment, give the agent its full path, which `which partrun` prints.

It has tools for reading, creating projects, previewing and proposing. There is no tool for applying.

## Containers and CI

Set `PARTRUN_TOKEN`, and `PARTRUN_SERVER` if you host your own. These replace the saved credentials.

## License

The `partrun` package is licensed under the [Apache License 2.0](LICENSE). It covers only the `cli` folder. The server and the iPhone app in the [PartRun repository](https://github.com/Corvusar/partrun) are licensed under the AGPL, version 3 or later.
