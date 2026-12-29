# Contributing

Contributions are welcome: bug reports, fixes, tests, documentation and field experience.

For anything larger than a small fix, open an issue first and say what you want to change and why. PartRun has a narrow first version, and some decisions are already made. The [product brief](docs/product.md) and the [decisions](docs/decisions) say which. Security issues go through [SECURITY.md](SECURITY.md), never a public issue.

## Rules that matter here

- **Never lose a purchase.** What someone recorded offline has to survive a dead zone, a force-quit, a sign-out and a server error. Commands carry an ID, and repeating one changes nothing.
- **Agents propose, the engineer decides.** No agent token may approve a BOM change, buy, or reach another project's messages. The server enforces it, not the client.
- **Say exactly what works.** Mark anything you haven't tested, in code, UI and docs.
- **Read [AGENTS.md](AGENTS.md) before changing the app's design.** It covers Apple's guidelines, the design tokens and the string catalog.
- **Use only made-up data.** No real recovery keys, tokens, addresses or private projects in code, tests, screenshots or issues.
- **Keep dependencies few.** A new one needs a reason in the pull request and a line in [THIRD_PARTY.md](THIRD_PARTY.md). Its license has to fit the folder it lands in.

## Set up and test

You need Python 3.11 or later, and PostgreSQL 17 for the server's checks.

```sh
python -m venv .venv && . .venv/bin/activate
pip install -r server/requirements.txt -e 'cli[mcp]' pytest

python -m pytest -q cli/tests
python tools/check-strings.py
```

Each of these needs its own empty database whose name starts with `partrun_test_`. They refuse any other.

```sh
createdb partrun_test_ledger
DATABASE_URL=postgresql:///partrun_test_ledger python tools/check-ledger.py
createdb partrun_test_races
DATABASE_URL=postgresql:///partrun_test_races python tools/check-races.py
createdb partrun_test_cli
DATABASE_URL=postgresql:///partrun_test_cli python tools/check-cli.py
createdb partrun_test_relay
DATABASE_URL=postgresql:///partrun_test_relay python tools/check-relay.py
```

The relay check takes about two minutes and uses a stand-in for Codex, so it costs no usage.

The app needs a Mac with Apple silicon and Xcode 27. See [iOS development](docs/ios-development.md) for building, the model checks and the UI tests. Without a Mac, say so in the pull request, and a maintainer will run them.

## Pull requests

- One change per pull request, with the reason in its description.
- Add a test that fails without your change. For stock, quantities, sync and access, add it to the matching script in `tools/`.
- Update the document that describes the behavior.
- Say what you ran, and what you didn't.
- Tell us if an AI agent wrote a substantial part. You are responsible for what you submit either way.

## License of your contribution

You keep the copyright to your work. By contributing you agree to two things:

1. **It takes the license of the folder it lands in:** [Apache-2.0](cli/LICENSE) in `cli/`, [AGPL-3.0-or-later](LICENSE) everywhere else.
2. **The PartRun maintainers may also license it under other terms.** You grant Corvusar a perpetual, worldwide, non-exclusive, royalty-free and irrevocable right to use, change, distribute and sublicense your contribution, including under other licenses. This lets PartRun be offered on the App Store, whose terms conflict with the AGPL, and under a commercial license that helps pay for it. Whatever has been published under the AGPL stays available under the AGPL.

Sign off every commit with `git commit -s`. The sign-off line certifies the [Developer Certificate of Origin](https://developercertificate.org), which says that you have the right to submit the work, and confirms the two points above. If your employer owns what you write, get their permission first.
