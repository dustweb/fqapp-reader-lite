"""Verify the handoff between Apple plugin compilation and the next CI step."""

import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


HELPER = Path(__file__).resolve().parents[2] / "scripts/ci_plugin_host.sh"


class ApplePluginBuild(unittest.TestCase):
    def invoke(self, directory, command, **env):
        return subprocess.run(
            ["bash", str(HELPER), command],
            cwd=directory, capture_output=True, text=True, timeout=10,
            env=dict(os.environ, RUNNER_TEMP=directory, PATH=directory + ":" + os.environ["PATH"], **env),
        )

    def test_status_survives_step_boundary_and_includes_both_tools(self):
        for platform in ("ios-device", "ios-simulator", "macos"):
            for fail in ("", "rustup", "node"):
                with self.subTest(platform=platform, fail=fail), tempfile.TemporaryDirectory() as directory:
                    for tool in ("rustup", "node"):
                        stub = Path(directory) / tool
                        stub.write_text(
                            '#!/bin/bash\necho "$@"\n'
                            'if [[ "${0##*/}" == "$FAIL" ]]; then exit 43; fi\n'
                        )
                        stub.chmod(0o755)
                    start = self.invoke(directory, platform, FAIL=fail)
                    self.assertEqual(start.returncode, 0, start.stderr)
                    # Avoid the production one-second polling delay for each fast fixture.
                    status = Path(directory) / "ci-plugin-host" / "status"
                    deadline = time.monotonic() + 5
                    while not status.exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    self.assertTrue(status.exists(), "missing plugin exit status")
                    wait = self.invoke(directory, "wait")
                    self.assertEqual(wait.returncode == 0, not fail, wait.stdout)
                    self.assertIn("target add", wait.stdout)
                    self.assertEqual("--" + platform in wait.stdout, fail != "rustup")
                    # Reusing this directory must never treat the previous build as a new success.
                    self.assertNotEqual(self.invoke(directory, platform).returncode, 0)

    def test_missing_build_state_is_not_success(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertNotEqual(self.invoke(directory, "wait").returncode, 0)
