"""Runs one iPhone's UI tests on iOS 27.3, and saves whatever finished before the time is up."""
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
from pathlib import Path

RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
END = time.time() + 98 * 60  # the build stops at 120 minutes, and saving needs a few
OUT = Path("out")
PARTS = [
    ("iphone-17-pro-max", "iPhone 17 Pro Max", False, "testScreensInLight testScreensWithLargeText"),
    ("iphone-17e", "iPhone 17e", True, "testScreensInDark testScreensWithLargeText"),
    ("iphone-17", "iPhone 17", False, "testScreensInLight testScreensWithLargeText"),
    ("inventory", "iPhone 17", False, "testStorage testModelsOfTwoAccounts testUseStockAndInventory testTagsAndPrices testInstallAndPutBack "
     "testStockFirstAndBorrow testBuildPrintAndAssemble testPrintedPartsWithoutAPlan testBuildModel"),
    ("account", "iPhone 17", False, "testReplaceRecoveryKey testUnsentPurchaseAfterKeyReplacedElsewhere "
     "testReplacedKeyWhenTheAnswerIsLost testConnectComputer testMessagesFromAgentTab"),
    ("ledger", "iPhone 17", False, "testBOMConflict testOfflineRevisionAndPartSwap testPurchaseDuringSlowSync "
     "testProjectOfflineCreationAndStock testPurchaseUndoOfflineAndRecovery testProjectDeletedElsewhere "
     "testExpeditionNextStop"),
    ("field", "iPhone 17", False, "testEmptyRunScopes testScopedPurchaseAndCounter testLargeOrderAndLongCode"),
    ("dark", "iPhone 17", True, "testScreensInDark"),
]
PARTS = sorted((part for part in PARTS if part[1] == os.environ["DEVICE"]), key=lambda part: 0 if part[0] == "field" else 1)

TARGETED = os.getenv("FIELD_RETRY") == "1"
if TARGETED:
    started_at = float((OUT / "started").read_text())
    END = started_at + 36 * 60
    PARTS = [
        ("regressions", "iPhone 17", False, "testEmptyRunScopes testScopedPurchaseAndCounter testLargeOrderAndLongCode "
         "testBOMConflict testReplaceRecoveryKey testReplacedKeyWhenTheAnswerIsLost testBuildModel testUseStockAndInventory"),
        ("screens", "iPhone 17", False, "testScreensInLight testScreensWithLargeText"),
        ("dark", "iPhone 17", True, "testScreensInDark"),
    ]


def note(text):
    print(time.strftime("%T"), text, flush=True)
    with open(OUT / "results.txt", "a") as file:
        file.write(f"{time.strftime('%T')} {text}\n")


def run(args, minutes, log=None, env=None):
    """Returns the exit code, or None when it had to be stopped."""
    seconds = min(minutes * 60, END - time.time())
    if seconds < 30:
        return None
    with open(log or os.devnull, "a") as file:
        process = subprocess.Popen(args, stdout=file, stderr=file, env=env, start_new_session=True)
        try:
            return process.wait(seconds)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGINT)  # lets xcodebuild close the result bundle
            try:
                process.wait(40)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
            return None


def runner_died_before_testing(log):
    return ("Failed to install or launch the test runner" in log
            and "Mach error -308" in log and "Test Case '" not in log)


def ready(device, dark):
    simulator = (OUT / "device-id").read_text().strip()
    started = time.time()
    code = run(["xcrun", "simctl", "bootstatus", simulator, "-b"], 8)
    if dark:
        run(["xcrun", "simctl", "ui", simulator, "appearance", "dark"], 1)
    wait_until = started_at + 10 * 60 if TARGETED else started + 12 * 60
    while (load := os.getloadavg()[0]) >= 12 and time.time() < wait_until and END - time.time() > 180:
        time.sleep(10)
    note(f"{device}: boot {code}, load {load:.0f} after {time.time() - started:.0f} s")
    return simulator


simulator = current = None
for part, device, dark, tests in PARTS:
    folder = OUT / part
    folder.mkdir(parents=True, exist_ok=True)
    if END - time.time() < 180:
        note(f"{part}: not run, out of time")
        continue
    if current != (device, dark):
        if simulator and not TARGETED:
            run(["xcrun", "simctl", "shutdown", simulator], 2)
        simulator, current = ready(device, dark), (device, dark)
    before = set(Path(".build/ios").glob("test.*"))
    env = {**os.environ, "CI": "true", "TEST_RUNNER_PARTRUN_SERVER": "http://localhost:18771",
           "TEST_RUNNER_PARTRUN_SLOW_SERVER": "http://localhost:18772", "TEST_RUNNER_PARTRUN_DARK": "1" if dark else ""}
    if not dark:
        del env["TEST_RUNNER_PARTRUN_DARK"]
    command = ["tools/ios.sh", "test", f"platform=iOS Simulator,id={simulator}",
               *[f"-only-testing:PartRunUITests/PartRunUITests/{t}" for t in tests.split()],
               "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "900"]
    path = folder / "test.log"
    def execute():
        if not TARGETED:
            return run(command, 30, path, env)
        bundle = Path(tempfile.mkdtemp(prefix="test.", dir=".build/ios")) / "PartRun.xcresult"
        return run(["xcodebuild", "-project", "ios/PartRun.xcodeproj", "-scheme", "PartRun",
                    "-derivedDataPath", ".build/ios/DerivedData", "-clonedSourcePackagesDirPath", ".build/ios/SourcePackages",
                    "-parallel-testing-enabled", "NO", "-resultBundlePath", str(bundle), "-destination",
                    *command[2:], "test-without-building", "CODE_SIGNING_ALLOWED=NO"], 30, path, env)

    path.touch()
    code = execute()
    log = path.read_text(errors="replace")
    if code and runner_died_before_testing(log) and END - time.time() > 180:
        note(f"{part}: simulator service died before XCTest started, waiting and retrying once")
        path.rename(folder / "runner-launch.log")
        time.sleep(15)
        ready(device, dark)
        if END - time.time() > 60:
            code = execute()
            log = path.read_text(errors="replace")
    ended = re.findall(r"Test Case '-\[\S+ (\w+)\]' (passed|failed|skipped) \(([\d.]+)", log)
    note(f"{part}: exit {code}; " + ", ".join(f"{t} {how} {float(s):.0f}s" for t, how, s in ended))
    for missing in set(tests.split()) - {t for t, *_ in ended}:
        note(f"{part}: {missing} did not finish")
    for result in set(Path(".build/ios").glob("test.*")) - before:
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result / "PartRun.xcresult"),
                        "--output-path", str(folder / "shots" / result.name)], timeout=240)

subprocess.run("find out -name '*.png' -exec sips -Z 1300 {} + >/dev/null", shell=True)
for log in ("server", "slow"):
    subprocess.run(f"tail -100 /tmp/{log}.log > out/{log}.log", shell=True)
shutil.make_archive("results", "zip", "out")
