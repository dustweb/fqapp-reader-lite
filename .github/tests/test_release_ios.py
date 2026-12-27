"""Run the preview selector with a deterministic clock and a fake GitHub API."""

from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest
from unittest.mock import patch


WORKFLOW = (Path(__file__).resolve().parents[1] / "workflows/release.yml").read_text()
SELECTOR = textwrap.dedent(
    WORKFLOW.split("python3 - <<'PY'\n", 1)[1].split("\n          PY\n", 1)[0]
)


class PreviewSelector(unittest.TestCase):
    def select(self, *, status="in_progress", event="push", finish=0, latency=0,
               result=None, ignore_timeout=False, error=False, mandatory_wait=0):
        self.elapsed = 0
        self.polls = []

        def sleep(seconds):
            self.elapsed += seconds

        def api(cmd, **kwargs):
            path = cmd[-1]
            run = dict(id=4, head_branch="master", event="push", head_sha="abc",
                       status="completed", conclusion="success")
            if "/actions/workflows/" in path:
                name = path.split("/workflows/")[1].split(".yml")[0]
                run["id"] = ["android-apk", "windows", "linux", "ios"].index(name) + 1
                if name == "android-apk" and self.elapsed < mandatory_wait:
                    run.update(status="in_progress", conclusion=None)
                if name == "ios" and status != "completed":
                    run.update(status=status, conclusion=None)
                runs = [] if name == "ios" and status is None else [run]
                value = dict(workflow_runs=runs)
            elif path.endswith("/actions/runs/4"):
                timeout = kwargs["timeout"]
                self.assertGreater(timeout, 0)
                self.assertLessEqual(timeout, min(15, 4500 - self.elapsed))
                self.polls.append((self.elapsed, timeout))
                if error:
                    return subprocess.CompletedProcess(cmd, 1, "", "")
                if latency > timeout and not ignore_timeout:
                    sleep(timeout)
                    raise subprocess.TimeoutExpired(cmd, timeout)
                sleep(latency)
                if self.elapsed < finish:
                    run.update(status="in_progress", conclusion=None)
                run.update(result or {})
                value = run
            elif "/commits?" in path:
                value = [dict(sha="abc", parents=[])] if path.endswith("page=1") else []
            elif path.endswith("/releases/tags/preview"):
                return subprocess.CompletedProcess(cmd, 1, "", "HTTP 404")
            else:
                self.fail(path)
            return subprocess.CompletedProcess(cmd, 0, json.dumps(value), "")

        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "output"
            with (
                patch.dict(os.environ, GITHUB_REPOSITORY="acme/repo",
                           GITHUB_EVENT_NAME=event, GITHUB_OUTPUT=str(out)),
                patch("time.monotonic", side_effect=lambda: self.elapsed),
                patch("time.sleep", side_effect=sleep),
                patch("subprocess.run", side_effect=api),
                redirect_stdout(io.StringIO()),
            ):
                exec(SELECTOR, {})
            outputs = dict(line.split("=", 1) for line in out.read_text().splitlines())
        self.assertEqual(outputs["ready"], "true")
        for name in ("android", "windows", "linux"):
            self.assertEqual(outputs[name + "_sha"], "abc")
        return outputs["ios_id"]

    def test_final_poll_accounts_for_api_latency(self):
        self.assertEqual(self.select(finish=295, latency=0.2), "4")
        self.assertLessEqual(self.elapsed, 300)
        self.assertLessEqual(sum(self.polls[-1]), 300)

    def test_hung_call_times_out_and_late_success_is_discarded(self):
        self.assertEqual(self.select(latency=310), "")
        self.assertLessEqual(self.elapsed, 30)
        self.assertEqual(self.select(latency=310, ignore_timeout=True), "")
        self.assertEqual(self.select(finish=305, latency=19, ignore_timeout=True), "")
        self.assertEqual(self.select(finish=310, latency=0.2), "")
        self.assertLessEqual(self.elapsed, 300)

    def test_mandatory_builds_leave_only_the_remaining_global_budget(self):
        self.assertEqual(self.select(mandatory_wait=4470, finish=4501), "")
        self.assertGreater(len(self.polls), 0)
        self.assertLessEqual(self.elapsed, 4500)
        self.assertEqual(self.select(mandatory_wait=4500), "")
        self.assertEqual(self.polls, [])

    def test_skip_polling_when_ineligible(self):
        for status, event, expected in (
            ("completed", "push", "4"), (None, "push", ""), ("queued", "push", ""),
            ("in_progress", "workflow_dispatch", ""),
        ):
            with self.subTest(status=status, event=event):
                self.assertEqual(self.select(status=status, event=event), expected)
                self.assertEqual(self.polls, [])

    def test_failure_or_mismatch_uses_optional_fallback(self):
        self.assertEqual(self.select(error=True), "")
        for result in (dict(conclusion="failure"), dict(id=8), dict(head_branch="dev"),
                       dict(head_sha="def"), dict(event="pull_request")):
            with self.subTest(result=result):
                self.assertEqual(self.select(result=result), "")
                self.assertEqual(len(self.polls), 1)
