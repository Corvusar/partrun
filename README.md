<p align="center">
  <img alt="PartRun icon: a glass ball bearing with the PR monogram on its cap" src="docs/images/icon.png" width="160">
</p>

<h1 align="center">PartRun</h1>

<p align="center">
  <strong>Good things take parts.</strong><br><br>
  The whole bill of materials in your pocket. A parts ledger for people who build hardware: what it takes, what you already own, what's left to buy or print. Run it yourself or put an agent on it. Engineering on the move.
</p>

<p align="center">
  A <a href="https://corvusar.com">Corvusar</a> project.
</p>

<p align="center">
  <img alt="Platform: iOS 18+" src="https://img.shields.io/badge/platform-iOS%2018%2B-0969DA">
  <a href="https://pypi.org/project/partrun/"><img alt="partrun on PyPI" src="https://img.shields.io/pypi/v/partrun?color=8250DF"></a>
  <img alt="License: AGPL-3.0-or-later, CLI Apache-2.0" src="https://img.shields.io/badge/license-AGPL--3.0%20%C2%B7%20CLI%20Apache--2.0-1A7F37">
  <img alt="Status: pre-release" src="https://img.shields.io/badge/status-pre--release-BF5700">
</p>

## Contents

- [Why PartRun?](#why-partrun)
- [Getting started](#getting-started)
- [How it's built](#how-its-built)
- [Documentation](#documentation)
- [Contributing](#contributing)
- [Licensing](#licensing)
- [Trademarks](#trademarks)

## Why PartRun?

You've just left the hardware shop. Somewhere in your latest CAD revision, a goddamn bolt you forgot is waiting to ruin your afternoon.

Your computer holds the designs. Your workshop holds the parts. Your engineering agent, if you use one, knows what you're building. And you're standing three kilometers away, trying to remember whether you need M3 × 12 or M3 × 16 screws.

**PartRun brings them together, on the phone in your hand.**

## What it does

| You ask | PartRun answers |
|---|---|
| **Can I leave this shop yet?** | One shopping list across all your projects, with what is left to buy. It works without signal, and your purchases sync when you're back online. |
| **What still needs to be built?** | Each project's bill of materials, what is printed, the assembly steps and a 3D model. |
| **Do I already have this somewhere?** | Every part you own, where it is used, how many are free, and what you paid. |
| **Can we design this using parts I already own?** | Your agent reads your real stock and proposes changes. Only you can approve them. |
| **Will this fit the latest CAD revision?** | Message the agent session working on the project, with a photo if it helps. |
| **Where do I need to go next?** | Your saved shops, the order to visit them, and one reminder when you're near the next. |

## In the field

### The shop doesn't have your bearing

The shopkeeper is out of 608ZZ bearings but has a truckload of 628ZZs. Suddenly, you're revisiting high-school trigonometry and sketching a mechanical assembly on a photo of your own hand.

**Stop engineering like a caveman.**

Open PartRun and ask the agent working on your project:

> No 608ZZs here. Can we redesign around 628ZZs?

Don't even feel sorry. Let it revise the CAD, suggest another bearing, or discover a design flaw you didn't know you had. You might leave the shop with a better design than the one you walked in with.

### The last-minute CAD check

You're at the till. Ask the agent session that has been working on your robot:

> Before I leave, check the latest CAD revision against my shopping list. Have we missed anything?

It inspects the project on your workstation and proposes changes to the bill of materials. You approve them before you pay, not after you get home.

### Design around what you own

> I have two spare N20 motors, an ESP32 and a handful of bearings. Can we redesign the drivetrain around these?

Your agent checks what is actually on your shelf, and what is already promised to another project, before it designs something that needs another shopping trip.

### The design changes while you shop

Your design needs four bearings, and you've bought all four. Then a revision made while you were on the way raises it to six.

PartRun shows **two left to buy**. It doesn't forget the four in your bag, and it doesn't send you back for six more.

No agent needed for that one. It's what a ledger is for.

## Works with

| | Read projects and stock, propose changes | Live messages from your phone |
|---|---|---|
| **Codex** | Yes, by command line or MCP | Yes, while `partrun bridge run` is running on the computer where Codex works (tested on Linux) |
| **Claude Code** | Yes, by command line or MCP | Not yet |
| **Other agents** | Yes, if they can run commands or use MCP | Not yet |
| **No agent** | You do it all in the app | Not needed |

No agent can approve its own proposals. When an agent asks to run a command or change a file during a conversation, you allow or decline it from the phone.

## Yours to host

PartRun is open source, app and server included. Use the hosted server, or [run your own](#run-your-own-server) and keep your parts, projects and purchases on a machine you control. The app lets you choose when you create your account. The hosted server is free and comes with no warranty.

Your project files stay on your workstation either way. The server gets only what you or your agent put in PartRun: parts, plans, uploaded 3D models, messages, replies and photos. It also carries the commands and file names an agent asks you to approve, never their output. What you share with an agent still goes to that agent's provider.

## Status

PartRun is pre-release software.

- **The server, the CLI and the relay** have integration tests that cover permissions, repeated and simultaneous requests, and lost connections.
- **The iPhone app** is tested on the simulator, on iPhone 17, 17 Pro Max and 17e.
- **Unsigned builds only.** There is no App Store or TestFlight release yet.
- **Live messages work with Codex, and are tested on Linux only.** Other agents can use the CLI and MCP, but can't receive messages yet.

Android follows as a separate native client. The [development plan](docs/development-plan.md) has the order.

## Getting started

### Connect an agent or a terminal

```sh
pip install partrun
partrun login CODE    # the code is in the app, under Settings → Computers
partrun projects
```

You need an account from the app first. See the [CLI guide](cli/README.md).

### Run your own server

Only if you don't want to use our free hosted server. With Docker, from a checkout of this repository:

```sh
export PARTRUN_POSTGRES_ADMIN_PASSWORD=$(openssl rand -hex 24) PARTRUN_DB_PASSWORD=$(openssl rand -hex 24)
docker compose up -d --build
curl http://127.0.0.1:18771/health
```

Keep both passwords: the database needs them again. The app connects only over HTTPS, so put the server behind a reverse proxy. [Self-hosting](docs/prototype-release.md#self-host) covers that, request limits and backups.

### Build the app

You need a Mac with Apple silicon, Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
tools/ios.sh build    # for the simulator
tools/ios.sh ipa      # an unsigned IPA
```

An unsigned IPA can't be installed as it is. Sign it with your own team, or import it into [LiveContainer](https://github.com/LiveContainer/LiveContainer). See [iOS development](docs/ios-development.md).

## How it's built

| Path | Contents |
|---|---|
| `server/` | The API: FastAPI and PostgreSQL. Accounts, the inventory ledger, connected computers and the message relay. |
| `cli/` | The `partrun` package: command line, MCP server, agent skill and the relay that runs on a workstation. |
| `ios/` | The SwiftUI iPhone app, generated with XcodeGen from `ios/project.yml`, and its UI tests. |
| `tools/` | Integration checks, build scripts and development helpers. |
| `deploy/` | Service, database and reverse-proxy configuration. |
| `docs/` | Product, design and API documents. |

## Documentation

- [Product brief](docs/product.md): who it is for, the workflow in the field and the scope of the first version.
- [System design](docs/architecture.md): ledger, offline sync, agents and access.
- [Ledger API](docs/ledger-api.md): commands, change feed, migration and tests.
- [CLI, MCP and agent skill](docs/cli.md): who can do what, and how to release the package.
- [Workstation relay](docs/relay.md): how a message reaches a Codex thread exactly once.
- [Prototype guide](docs/prototype-release.md): accounts, recovery keys, using the app and hosting a server.
- [iPhone UX](docs/ux.md), [design and localization](docs/ios-design.md), and an early [browser prototype](docs/partrun-prototype.html).
- [iOS development](docs/ios-development.md): building, the UI tests and the GitHub runner.
- [Development plan](docs/development-plan.md) and decisions on [native mobile](docs/decisions/0001-native-mobile.md) and the [inventory ledger](docs/decisions/0002-inventory-ledger.md).

## Contributing

Contributions are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) has the rules, the tests to run and the terms for contributions. Report security issues privately, as [SECURITY.md](SECURITY.md) describes.

## Licensing

Copyright © 2026 Corvusar and PartRun contributors.

| Path | License |
|---|---|
| `cli/` | [Apache-2.0](cli/LICENSE) |
| Everything else | [AGPL-3.0-or-later](LICENSE) |

You can use, change and share PartRun. If you pass on a changed app, or let other people use a changed server, the AGPL asks you to offer them its source under the same license. Using `partrun` in your own tools has no such condition. PartRun comes with no warranty.

[THIRD_PARTY.md](THIRD_PARTY.md) lists the components PartRun uses and their licenses.

## Trademarks

PartRun is an independent project. It is not affiliated with, endorsed by or sponsored by OpenAI, Anthropic, Apple or Google. Codex, Claude Code, iPhone, Apple Maps, Google Maps and other names belong to their owners and are used only to describe what PartRun works with.
