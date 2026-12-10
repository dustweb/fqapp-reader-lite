#!/usr/bin/env python3
"""Install the actual App, await its healthy RootShell, and retain a screenshot."""
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import time


started_at = time.monotonic()
# One attempt hit the 180-second handshake deadline; the same App artifact
# passed on rerun. Allow more startup headroom while keeping the health checks
# and a bounded failure, without treating the timeout as proof of its cause.
startup_timeout = 300


def run(label, *args):
    stage_started = time.monotonic()
    print(f"IOS_SMOKE_STAGE_START {label} elapsed={stage_started - started_at:.1f}s", flush=True)
    result = subprocess.check_output(args, text=True).strip()
    print(
        f"IOS_SMOKE_STAGE_DONE {label} duration={time.monotonic() - stage_started:.1f}s",
        flush=True,
    )
    return result


root = pathlib.Path(__file__).resolve().parent.parent
app = root / "build/ios/iphonesimulator/Runner.app"
evidence = root / "build/validation/ios"
evidence.mkdir(parents=True, exist_ok=True)
info = plistlib.loads((app / "Info.plist").read_bytes())
bundle = info["CFBundleIdentifier"]
available = json.loads(run("list-devices", "xcrun", "simctl", "list", "devices", "available", "--json"))
iphones = [device for runtime, devices in available["devices"].items()
           if ".iOS-" in runtime for device in devices
           if device.get("isAvailable") and device["name"].startswith("iPhone")]
if not iphones:
    raise SystemExit("No existing iPhone simulator is available")
device = next((device for device in iphones if device["state"] == "Booted"), iphones[0])
udid = device["udid"]
if device["state"] != "Booted":
    run("boot", "xcrun", "simctl", "boot", udid)
run("bootstatus", "xcrun", "simctl", "bootstatus", udid, "-b")
run("install", "xcrun", "simctl", "install", udid, str(app))
log = evidence / "simulator-launch.log"
generated = (root / "lib/src/rust/frb_generated.dart").read_text(encoding="utf-8")
expected_hash = int(re.search(r"int get rustContentHash => (-?\d+);", generated)[1])
with log.open("w", encoding="utf-8") as output:
    launch_started = time.monotonic()
    print(f"IOS_SMOKE_STAGE_START launch elapsed={launch_started - started_at:.1f}s", flush=True)
    process = subprocess.Popen(
        ["xcrun", "simctl", "launch", "--console", "--terminate-running-process", udid, bundle],
        stdout=output, stderr=subprocess.STDOUT,
    )
    try:
        deadline = time.monotonic() + startup_timeout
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
        print(
            f"IOS_SMOKE_STAGE_DONE launch-to-handshake duration={time.monotonic() - launch_started:.1f}s",
            flush=True,
        )
        # Keep it running beyond startup; retain the actual simulator rendering.
        time.sleep(5)
        if process.poll() is not None:
            raise RuntimeError("App exited immediately after startup")
        screenshot = evidence / "main-screen.png"
        run("screenshot", "xcrun", "simctl", "io", udid, "screenshot", str(screenshot))
        records = {
            "app_commit": run("commit", "git", "-C", str(root), "rev-parse", "HEAD"),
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
        cleanup_started = time.monotonic()
        print(f"IOS_SMOKE_STAGE_START cleanup elapsed={cleanup_started - started_at:.1f}s", flush=True)
        subprocess.run(["xcrun", "simctl", "terminate", udid, bundle], check=False)
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=10)
        print(log.read_text(encoding="utf-8", errors="replace")[-16000:])
        print(
            f"IOS_SMOKE_STAGE_DONE cleanup duration={time.monotonic() - cleanup_started:.1f}s "
            f"total={time.monotonic() - started_at:.1f}s",
            flush=True,
        )
