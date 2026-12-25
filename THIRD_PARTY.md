# Third-party components

PartRun includes no third-party source code. Everything below is installed separately or comes with the platform. When you add, remove or replace a component, update this file in the same change.

## Server

Installed from [`server/requirements.txt`](server/requirements.txt), which pins the versions.

| Component | License | Use |
|---|---|---|
| [FastAPI](https://github.com/fastapi/fastapi), with [Starlette](https://github.com/Kludex/starlette) and [Pydantic](https://github.com/pydantic/pydantic) | MIT, BSD-3-Clause, MIT | HTTP API and validation |
| [Uvicorn](https://github.com/Kludex/uvicorn) | BSD-3-Clause | HTTP server |
| [Psycopg 3](https://github.com/psycopg/psycopg) | LGPL-3.0-only | PostgreSQL driver, used unmodified as a library. Its binary package brings libpq and OpenSSL under their own licenses. |

The containers start from the official [`python`](https://hub.docker.com/_/python) and [`postgres`](https://hub.docker.com/_/postgres) images. Someone who passes on a built image also passes on what is inside those, under its own licenses.

## `partrun` package

Declared in [`cli/pyproject.toml`](cli/pyproject.toml) and installed by `pip`. The package contains none of them.

| Component | License | Use |
|---|---|---|
| [HTTPX](https://github.com/encode/httpx) | BSD-3-Clause | HTTP client |
| [Pydantic](https://github.com/pydantic/pydantic) | MIT | Checking a BOM change or build plan |
| [Typer](https://github.com/fastapi/typer) | MIT | Command line |
| [MCP Python SDK](https://github.com/modelcontextprotocol/python-sdk) | MIT | Only with the `mcp` extra |

## iPhone app

The app has no third-party packages. It uses Apple's frameworks and the SQLite that comes with iOS. [XcodeGen](https://github.com/yonaskolb/XcodeGen) (MIT) generates the Xcode project and is not part of the app. Icons are Apple's SF Symbols, drawn by the system under Apple's terms.

## Development and hosting

pytest (MIT) runs the CLI's tests. The GitHub workflows use GitHub's own actions (MIT) and the PyPA publishing action (BSD-3-Clause). [`deploy/part-run.caddy`](deploy/part-run.caddy) is a configuration for [Caddy](https://github.com/caddyserver/caddy) (Apache-2.0) with its Cloudflare DNS module (Apache-2.0). None of them are distributed here.

## Services

Codex, Claude Code, Apple Maps and Google Maps are separate products with their own terms. PartRun talks to the ones you choose to use.
