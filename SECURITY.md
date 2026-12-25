# Security

## Reporting a vulnerability

Please report security issues privately through GitHub: on this repository's **Security** tab, choose **Report a vulnerability**. Don't open a public issue for them.

Include what you found, how to reproduce it, and which part and version you used (`partrun --version`, the app build, or the server commit). Never include a recovery key, a token, a connect code or anyone's private project data. You'll get a reply as soon as a maintainer can look at it. PartRun is a small project, so there is no guaranteed response time.

## Scope

In scope: PartRun's own code, meaning the server (`server/`), the `partrun` command, its MCP server and the workstation relay (`cli/`), the iPhone app (`ios/`), and the deployment, build and CI scripts. Examples:

- Reading or changing another account's projects, stock, messages or photos.
- An agent token doing something only the engineer may do, such as applying a proposal or sending a message.
- Access that survives after a computer is disconnected or the recovery key is replaced.
- A connect code that works twice, after it expired, or for the wrong purpose.
- The relay working outside an allowed checkout, or running something the engineer declined.
- A crafted model, photo or build plan that crashes the server or the app, or gets past their checks.

By design, whoever holds a recovery key has full access to that account, and there is no reset. An agent with a shell can do anything your user account on that computer can do. PartRun limits what it can change in PartRun, not on the computer.

Issues in FastAPI, PostgreSQL, Codex, iOS or another component belong upstream. If the way PartRun uses the component is at fault, report it here.

## Testing

Test on your own server ([self-hosting](docs/prototype-release.md#self-host)) with made-up projects. Don't load-test the hosted server, guess codes or keys on it, or touch accounts that aren't yours.

## Supported versions

Fixes land on `main` and go out with the next release of `partrun` and the next update of the hosted server. Earlier releases are not patched. If you host your own server, follow `main`.
