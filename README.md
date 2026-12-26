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

- [What it does](#what-it-does)
- [Status](#status)
- [Getting started](#getting-started)
- [Repository layout](#repository-layout)
- [Documentation](#documentation)
- [Contributing](#contributing)
- [Licensing](#licensing)
- [Trademarks](#trademarks)

## What it does

You plan a build at a desk and buy it at a counter, often without signal. PartRun keeps both on the same page.

- **Shopping.** One list across all projects, with what is left to buy. It works offline and never loses a purchase.
- **Projects.** The bill of materials of each one, what is printed, the assembly steps and a 3D model.
- **Inventory.** Every part: where it is used, what nobody has reserved, its tags, what it costs and what was paid.
- **Agents.** The [`partrun` command](cli/README.md) lets an agent such as Codex or Claude Code read projects and stock and propose changes, from a terminal or through MCP. **Only the engineer can approve them.**
- **Messages.** Ask the Codex thread working on a project from the phone, with a photo, and answer its questions and approvals.
- **Expedition.** Saved shops, the order to visit them, and one reminder when you're near the next.

## Status

PartRun is pre-release software.

- **The server, the CLI and the relay** have integration tests that cover permissions, repeated and simultaneous requests, and lost connections.
- **The iPhone app** is tested on the simulator, on iPhone 17, 17 Pro Max and 17e. A full pass of every screen on a physical iPhone is still open.
- **Unsigned builds only.** There is no App Store or TestFlight release yet.
- **Messages work with Codex on Linux.** Other agents can use the CLI and MCP, but can't receive messages yet.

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

With Docker, from a checkout of this repository:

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

## Repository layout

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
