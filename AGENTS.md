# PartRun

Mobile v1 is native Swift and SwiftUI for iPhone. Use [the development plan](docs/development-plan.md) for execution, and [CONTRIBUTING.md](CONTRIBUTING.md) for the tests to run.

Before designing or changing the UX, research the current Apple Human Interface Guidelines for the affected flow. Start with the [HIG research and handoff notes](docs/ios-design.md). Record the date, primary Apple sources, decisions, and what needs validation in that document before implementing the change. Link it from the pull request.

Use the design system's semantic color, typography and spacing keys. Use stable localization keys for app-authored copy and accessibility labels. English is the sole v1 language in the string catalog, with localization infrastructure ready for additional languages. The [design and localization contract](docs/ios-design.md) defines what belongs in each source.

Use the [iOS development runbook](docs/ios-development.md) for building, testing and cache cleanup.
