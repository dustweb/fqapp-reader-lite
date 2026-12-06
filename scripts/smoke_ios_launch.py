#!/usr/bin/env python3
"""Install the actual App, await its healthy RootShell, and retain a screenshot."""
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import time


def run(*args):
    return subprocess.check_output(args, text=True).strip()


root = pathlib.Path(__file__).resolve().parent.parent
app = root / "build/ios/iphonesimulator/Runner.app"
evidence = root / "build/validation/ios"
evidence.mkdir(parents=True, exist_ok=True)
info = plistlib.loads((app / "Info.plist").read_bytes())
bundle = info["CFBundleIdentifier"]
available = json.loads(run("xcrun", "simctl", "list", "devices", "available", "--json"))
iphones = [device for runtime, devices in available["devices"].items()
           if ".iOS-" in runtime for device in devices
           if device.get("isAvailable") and device["name"].startswith("iPhone")]
if not iphones:
    raise SystemExit("No existing iPhone simulator is available")
device = next((device for device in iphones if device["state"] == "Booted"), iphones[0])
udid = device["udid"]
if device["state"] != "Booted":
    run("xcrun", "simctl", "boot", udid)
run("xcrun", "simctl", "bootstatus", udid, "-b")
run("xcrun", "simctl", "install", udid, str(app))
log = evidence / "simulator-launch.log"
generated = (root / "lib/src/rust/frb_generated.dart").read_text(encoding="utf-8")
expected_hash = int(re.search(r"int get rustContentHash => (-?\d+);", generated)[1])
with log.open("w", encoding="utf-8") as output:
    process = subprocess.Popen(
        ["xcrun", "simctl", "launch", "--console", "--terminate-running-process", udid, bundle],
        stdout=output, stderr=subprocess.STDOUT,
    )
    try:
        deadline = time.monotonic() + 180
        result = None
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError(f"App console exited during startup: {process.returncode}")
            text = log.read_text(encoding="utf-8", errors="replace")
            match = re.search(r'FQAPP_IOS_SMOKE (\{[^\n]+\})', text)
            if match:
                result = json.loads(match[1])
                break
            time.sleep(1)
        if result != {"version": "fqapi_core 0.1.0", "hash": expected_hash,
                      "backendHealthy": True, "rootShellRendered": True}:
            raise RuntimeError(f"App did not confirm a healthy rendered main screen: {result}")
        # Keep it running beyond startup; retain the actual simulator rendering.
        time.sleep(5)
        if process.poll() is not None:
            raise RuntimeError("App exited immediately after startup")
        screenshot = evidence / "main-screen.png"
        run("xcrun", "simctl", "io", udid, "screenshot", str(screenshot))
        records = {
            "app_commit": run("git", "-C", str(root), "rev-parse", "HEAD"),
            "app_version": f'{info["CFBundleShortVersionString"]}+{info["CFBundleVersion"]}',
            "device": device, "handshake": result,
            "simulator_executable_sha256": hashlib.sha256((app / "Runner").read_bytes()).hexdigest(),
            "screenshot_sha256": hashlib.sha256(screenshot.read_bytes()).hexdigest(),
            "physical_device_runtime_verified": False,
            "device_validation": "compile-and-link-only",
        }
        (evidence / "validation.json").write_text(json.dumps(records, indent=2) + "\n", encoding="utf-8")
        print(json.dumps(records, indent=2))
    finally:
        subprocess.run(["xcrun", "simctl", "terminate", udid, bundle], check=False)
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=10)
        print(log.read_text(encoding="utf-8", errors="replace")[-16000:])
