"""Runs counterbalanced A/B + B/A empirical benchmarks across two fresh iOS 27.3 simulator boots,
plus testBuildModel verification on the candidate build, and archives all logs and metrics."""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

END = time.time() + 102 * 60  # the build stops at 120 minutes, leaving ample margin to archive
OUT = Path("out")
DEVICE = os.environ.get("DEVICE", "iPhone 17")
BUNDLE_ID = "com.corvusar.partrun"

BENCH_TESTS = [
    "testBenchmarkColdLaunch",
    "testBenchmarkPurchaseAndSync",
    "testBenchmarkInventoryScroll",
    "testBenchmarkModelInteraction",
]


def note(text):
    print(time.strftime("%T"), text, flush=True)
    with open(OUT / "results.txt", "a") as file:
        file.write(f"{time.strftime('%T')} {text}\n")


def detect_runtime():
    env_file = OUT / "runtime.env"
    if env_file.exists():
        for line in env_file.read_text().splitlines():
            if line.startswith("SELECTED_RUNTIME="):
                return line.split("=", 1)[1].strip()
    data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "--json", "runtimes", "available"], text=True))
    runtimes = [r for r in data["runtimes"]
                if r.get("isAvailable") and r.get("identifier", "").startswith("com.apple.CoreSimulator.SimRuntime.iOS-27")]
    for r in runtimes:
        if r["identifier"] == "com.apple.CoreSimulator.SimRuntime.iOS-27-3":
            return r["identifier"]
    runtimes.sort(key=lambda r: [int(x) for x in r["version"].split(".")])
    return runtimes[-1]["identifier"]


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
            os.killpg(process.pid, signal.SIGINT)
            try:
                process.wait(40)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
            return None


def boot_fresh(name, runtime):
    simulator = subprocess.check_output(["xcrun", "simctl", "create", name, DEVICE, runtime], text=True).strip()
    started = time.time()
    code = run(["xcrun", "simctl", "bootstatus", simulator, "-b"], 8)
    while (load := os.getloadavg()[0]) >= 12 and time.time() - started < 8 * 60:
        time.sleep(10)
    note(f"{name} ({DEVICE}): boot {code}, load {load:.1f} after {time.time() - started:.0f} s")
    return simulator


def find_xctestrun(variant):
    products = Path(f".build/ios/DerivedData-{variant}/Build/Products")
    matches = sorted(products.glob("*.xctestrun"))
    if not matches:
        raise RuntimeError(f"No .xctestrun found in {products}")
    return str(matches[0])


def run_suite(label, simulator, xctestrun, tests, benchmark=True, signposts=False, export_shots=False):
    folder = OUT / label
    folder.mkdir(parents=True, exist_ok=True)
    if END - time.time() < 180:
        note(f"{label}: skipped, out of time")
        return

    # Clean app container between variants so SQLite / caches start identical.
    run(["xcrun", "simctl", "uninstall", simulator, BUNDLE_ID], 1)

    result_bundle = folder / "PartRun.xcresult"
    if result_bundle.exists():
        shutil.rmtree(result_bundle)

    env = {
        **os.environ,
        "CI": "true",
        "TEST_RUNNER_PARTRUN_SERVER": "http://localhost:18771",
        "TEST_RUNNER_PARTRUN_SLOW_SERVER": "http://localhost:18772",
    }
    if benchmark:
        env["TEST_RUNNER_PARTRUN_BENCHMARK"] = "1"
    if signposts:
        env["TEST_RUNNER_PARTRUN_BENCHMARK_SIGNPOSTS"] = "1"

    cmd = [
        "xcodebuild", "test-without-building",
        "-xctestrun", xctestrun,
        "-destination", f"platform=iOS Simulator,id={simulator}",
        "-parallel-testing-enabled", "NO",
        "-resultBundlePath", str(result_bundle),
        *[f"-only-testing:PartRunUITests/PartRunUITests/{t}" for t in tests],
        "-test-timeouts-enabled", "YES",
        "-maximum-test-execution-time-allowance", "900",
    ]
    load_before = os.getloadavg()[0]
    code = run(cmd, 25, folder / "test.log", env)
    load_after = os.getloadavg()[0]

    log = (folder / "test.log").read_text(errors="replace")
    ended = re.findall(r"Test Case '-\[\S+ (\w+)\]' (passed|failed|skipped) \(([\d.]+)", log)
    note(f"{label}: exit {code}, load {load_before:.1f}->{load_after:.1f}; "
         + ", ".join(f"{t} {how} {float(s):.1f}s" for t, how, s in ended))
    for missing in set(tests) - {t for t, *_ in ended}:
        note(f"{label}: {missing} did not finish")

    # Log every XCTMetric measured line into results.txt for immediate inspection.
    measured_lines = [line.strip() for line in log.splitlines() if "measured [" in line]
    if measured_lines:
        with open(OUT / "results.txt", "a") as file:
            file.write(f"--- metrics: {label} ---\n")
            for line in measured_lines:
                file.write(f"  {line}\n")

    # Export structured metrics JSON if supported by xcresulttool.
    if result_bundle.exists():
        run(["xcrun", "xcresulttool", "get", "test-results", "metrics", "--path", str(result_bundle)],
            2, folder / "metrics.json")
        if export_shots:
            run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result_bundle),
                 "--output-path", str(folder / "shots")], 4)
        # Keep xcresult out of the zip to keep artifact small and fast; logs + JSON + shots are preserved.
        shutil.rmtree(result_bundle, ignore_errors=True)


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--print-runtime":
        print(detect_runtime())
        return

    runtime = detect_runtime()
    baseline_run = find_xctestrun("baseline")
    candidate_run = find_xctestrun("candidate")
    note(f"Starting counterbalanced 2-boot A/B + B/A benchmark on {DEVICE} ({runtime})")

    # Boot 1: Baseline -> Candidate -> testBuildModel verification
    sim1 = boot_fresh("PartRun Bench Boot 1", runtime)
    try:
        run_suite("boot1-baseline", sim1, baseline_run, BENCH_TESTS, benchmark=True, signposts=False)
        run_suite("boot1-candidate", sim1, candidate_run, BENCH_TESTS, benchmark=True, signposts=True)
        run_suite("boot1-verify-model", sim1, candidate_run, ["testBuildModel"], benchmark=False, export_shots=True)
    finally:
        run(["xcrun", "simctl", "delete", sim1], 2)

    # Boot 2: Candidate -> Baseline (counterbalanced order across a second cold simulator boot)
    if END - time.time() > 15 * 60:
        sim2 = boot_fresh("PartRun Bench Boot 2", runtime)
        try:
            run_suite("boot2-candidate", sim2, candidate_run, BENCH_TESTS, benchmark=True, signposts=True)
            run_suite("boot2-baseline", sim2, baseline_run, BENCH_TESTS, benchmark=True, signposts=False)
        finally:
            run(["xcrun", "simctl", "delete", sim2], 2)
    else:
        note("Boot 2 skipped: insufficient time remaining")

    subprocess.run("find out -name '*.png' -exec sips -Z 1300 {} + >/dev/null 2>&1 || true", shell=True)
    for log in ("server", "slow"):
        subprocess.run(f"tail -100 /tmp/{log}.log > out/{log}.log", shell=True)
    shutil.make_archive("results", "zip", "out")
    note("Archived results.zip")


if __name__ == "__main__":
    main()
