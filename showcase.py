"""Photographs the app with one project on a throwaway server on this Mac. Only on ci/codemagic.

showcase.enc holds the project and what to do with it, encrypted because this repository is public. It opens with
SHOWCASE_KEY, which is given to the build when it is started by hand."""
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tarfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from uuid import uuid4

ORIGIN = os.environ.get("SHOWCASE_SERVER", "http://localhost:18771")
OUT = Path("out")


def http(method, path, body=None, token=None, raw=None):
    request = urllib.request.Request(f"{ORIGIN}/v1/{path}", method=method,
                                     data=raw if raw is not None else None if body is None else json.dumps(body).encode())
    request.add_header("Content-Type", "application/json" if raw is None else "application/octet-stream")
    request.add_header("X-PartRun-Device", str(uuid4()))
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            text = response.read()
    except urllib.error.HTTPError as error:
        raise SystemExit(f"{method} {path}: {error.code} {error.read()[:300]!r}")
    return json.loads(text) if text else None


def scene():
    """Unpacks the scene once. SHOWCASE_DATA names a folder that already has it."""
    folder = Path(os.environ.get("SHOWCASE_DATA", "/tmp/showcase"))
    if not folder.exists():
        plain = subprocess.run(["openssl", "enc", "-d", "-aes-256-cbc", "-pbkdf2", "-iter", "600000", "-md", "sha256",
                                "-in", "showcase.enc", "-pass", "env:SHOWCASE_KEY"], check=True, capture_output=True).stdout
        folder.mkdir()
        with tarfile.open(fileobj=io.BytesIO(plain)) as archive:
            for name in ("scene.py", "project.json", "model.prm"):
                (folder / name).write_bytes(archive.extractfile(name).read())
    sys.path.insert(0, str(folder))
    import scene
    return scene, folder


def stay_online(host):
    """The app shows a workstation as online while it has been heard from in the last minute."""
    def beat():
        while True:
            try:
                http("GET", "bridge/inbox?wait=0", token=host)
            except (SystemExit, OSError):
                pass
            time.sleep(20)
    threading.Thread(target=beat, daemon=True).start()


def note(text):
    print(time.strftime("%T"), text, flush=True)
    with open(OUT / "results.txt", "a") as file:
        file.write(f"{time.strftime('%T')} {text}\n")


def photograph(name, simulator, end, look):
    """One pass. Its pictures are kept even if it stops early."""
    made, folder = scene()
    key, host = made.seed(http, folder)
    stay_online(host)
    subprocess.run(["xcrun", "simctl", "ui", simulator, "appearance", look], timeout=60)
    bundle = Path(".build/ios") / f"showcase-{look}.xcresult"
    env = {**os.environ, "TEST_RUNNER_PARTRUN_SERVER": ORIGIN, "TEST_RUNNER_SHOWCASE_RECOVERY": key,
           **{f"TEST_RUNNER_SHOWCASE_{name}": text for name, text in made.NAMES.items()}}
    env.pop("SHOWCASE_KEY", None)
    with open(OUT / f"{look}.log", "w") as log:
        process = subprocess.Popen(
            ["xcodebuild", "-project", "ios/PartRun.xcodeproj", "-scheme", "PartRun", "-derivedDataPath", ".build/ios/DerivedData",
             "-clonedSourcePackagesDirPath", ".build/ios/SourcePackages", "-parallel-testing-enabled", "NO",
             "-resultBundlePath", str(bundle), "-destination", f"platform=iOS Simulator,id={simulator}",
             f"-only-testing:PartRunUITests/PartRunUITests/{name}", "test-without-building", "CODE_SIGNING_ALLOWED=NO"],
            stdout=log, stderr=log, env=env, start_new_session=True)
        try:
            code = process.wait(max(30, end - time.time()))
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGINT)  # lets xcodebuild close the result bundle
            try:
                process.wait(40)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
            code = "stopped, out of time"
    note(f"{look}: {code}")
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
                    "--output-path", str(OUT / look)], timeout=180)


def main():
    started = float((OUT / "started").read_text())
    simulator = (OUT / "device-id").read_text().strip()
    subprocess.run(["xcrun", "simctl", "bootstatus", simulator, "-b"], timeout=480)
    subprocess.run(["xcrun", "simctl", "status_bar", simulator, "override", "--time", "9:41", "--batteryState", "charged",
                    "--batteryLevel", "100", "--wifiBars", "3"], timeout=60)
    while os.getloadavg()[0] >= 12 and time.time() < started + 10 * 60:
        time.sleep(10)
    note(f"ready after {time.time() - started:.0f} s, load {os.getloadavg()[0]:.0f}")
    photograph("testShowcase", simulator, started + 23 * 60, "light")
    if time.time() < started + 21 * 60:
        photograph("testShowcaseShort", simulator, started + 26 * 60, "dark")
    subprocess.run("find out -name '*.png' -exec sips -Z 1600 {} + >/dev/null 2>&1", shell=True)
    subprocess.run("tail -200 /tmp/server.log > out/server.log", shell=True)
    shutil.make_archive("results", "zip", "out")
    # The build's page is public on CircleCI.
    subprocess.run(["openssl", "enc", "-aes-256-cbc", "-pbkdf2", "-iter", "600000", "-md", "sha256", "-salt", "-in", "results.zip",
                    "-out", "results.enc", "-pass", "env:SHOWCASE_KEY"], check=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["seed"]:
        made, folder = scene()
        print(made.seed(http, folder)[0][:9] + "…")
    else:
        main()
