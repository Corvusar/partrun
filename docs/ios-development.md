# iOS development Mac

Use a Mac you can work on directly, or reach one from Linux over SSH. Keep credentials in the SSH configuration outside the repository. Building the app takes Xcode 27, which needs Apple silicon. An Intel Mac with Xcode 26 can still run `check-models`.

## Sync and prepare

From a committed PartRun branch, run `tools/sync-dev-mac.sh` with `PARTRUN_MAC` set to the Mac's SSH name. It transfers the current branch's Git bundle to `~/partrun` there. The Mac receives the same commits and scripts without your local untracked files or Git credentials. The script fast-forwards a clean checkout on the same branch.

```sh
PARTRUN_MAC=my-mac tools/sync-dev-mac.sh
ssh my-mac 'cd ~/partrun && tools/ios.sh doctor && tools/ios.sh clean && tools/ios.sh prepare && tools/ios.sh smoke'
```

- `doctor` reports macOS, CPU architecture, active Xcode, the simulator SDK and installed runtimes, and disk space. Set an explicit `DEVELOPER_DIR` if a task needs a different Xcode installation. Verify host compatibility before choosing a newer Xcode. [Apple Xcode support matrix](https://developer.apple.com/xcode/system-requirements/) · [Xcode CLI reference](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference)
- `clean` clears this checkout's DerivedData and cloned Swift packages under `.build/ios`. Shared Xcode caches and simulator data are outside that directory.
- `prepare` creates the dedicated `PartRun iPhone 17` simulator for the installed 26.2 runtime if it does not exist. Pass a runtime identifier to use a different installed runtime.
- `smoke` compiles and links a temporary native SwiftUI binary against the host's iPhone Simulator SDK. The result checks the compiler and SDK on the Mac. App builds, simulator launches, signing and physical device tests are separate milestones.

XcodeGen generates the Xcode project and shared schemes from `ios/project.yml`. `tools/ios.sh build` builds for the simulator and `tools/ios.sh test 'platform=iOS Simulator,id=UUID'` runs the selected simulator's tests. The UI test creates accounts, so it skips unless `TEST_RUNNER_PARTRUN_SERVER` names a disposable server such as `http://localhost:18771`. Start that server with `PARTRUN_SAMPLE_DATA=1`, because the tests expect the sample projects. `testPurchaseDuringSlowSync` also needs `TEST_RUNNER_PARTRUN_SLOW_SERVER`, a second server on the same database started from `tools/slow_server.py`, and skips without it. To use a server running on Linux, forward it with `ssh -R 18771:localhost:18771 my-mac`. Find an available ID with `xcrun simctl list devices available`. `tools/ios.sh ipa` makes the unsigned arm64 package for LiveContainer. Keep TestFlight credentials out of the repo. [Prototype guide](prototype-release.md)

## Xcode 27 on GitHub

IPAs are built with the iOS 27 SDK, so they are built here. It still runs on iOS 18. Xcode 27 runs only on Apple silicon, so [the iOS workflow](../.github/workflows/ios.yml) builds with it on GitHub's `xcode-27` runner. It takes most of an hour, so it runs only for a push to `ci/ios`:

```sh
git push -f origin HEAD:ci/ios
```

One job makes the unsigned IPA and runs the model checks. Six short ones each start a disposable server and run part of the UI tests: three on iPhone 17, and one per size that walks every screen at the default and a large text size. They are separate because GitHub sometimes loses a Mac, and then only that part is missing. For now the UI tests run with Xcode 26.6 on iOS 26.5, because [a booted simulator overloads GitHub's Xcode 27 Macs](https://github.com/actions/runner-images/issues/15553). `Xcode26.swift` fills in the few calls Xcode 26 lacks. Check the iOS 27 look on an iPhone until the tests can move back. A new test has to be added to one of them in the workflow. Put `[ipa]` in the commit message to build only the IPA, or `[tests]` to run only the tests. A last job puts the logs, screenshots and IPA in a single commit on `ci/ios-results`, replaced on every run, so results can be read with Git alone. Use only made-up projects in these tests. [Runner images](https://github.com/actions/runner-images) · [Xcode 27 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes)

## Offline regression checks

Use an empty, disposable PostgreSQL database and a loopback server for UI tests. The simulator runner takes the URL from `TEST_RUNNER_PARTRUN_SERVER` and requires localhost with an explicit port. Run the backend fixture suite on a separate empty `partrun_test_*` database.

```sh
TEST_RUNNER_PARTRUN_SERVER=http://localhost:18771 tools/ios.sh test 'platform=iOS Simulator,id=UUID'
```

The UI tests cover undo, a partial receipt, process termination, account recovery, a second session approving a four-to-six revision, and an incompatible part swap. They pause sync to keep commands local. To check the radio path on an iPhone, load a fresh list, turn on airplane mode with Wi-Fi off, buy two of four bearings, force-quit, relaunch and restore connectivity. Confirm two remaining and one receipt after refreshing twice. If the container denies Keychain, recover the same account after reconnecting. Keep the recovery key outside the test report.

## Project and stock regression checks

Run `tools/ios.sh check-models` on the Mac for a fast offline check of cache compatibility, projected revisions, conflict handling, CSV quoting and the 3D model reader. The reader is checked against `cart.prm`, a made-up cart that `tools/make-model-fixture.py` packs with the CLI. It first runs `tools/check-strings.py`, which also works on Linux. It fails when app copy uses a key missing from the string catalog, or a ternary of two keys that SwiftUI would show as raw text. The simulator suite also creates an offline project, adds and edits a component, force-quits, recovers the same account, orders five pieces and accepts one. A second test changes the same line from another session and exercises explicit reapplication. Others seed their own account through the API and cover the next stop advancing after a visit, Use Stock with On Hand, and reserving stock for a new line then borrowing between projects. Run these only against a disposable local endpoint with the latest schema.
