"""Exercise the exact GitHub Actions gate code with simulated job results."""
import json
from pathlib import Path
import subprocess
import sys
import textwrap
import unittest


WORKFLOW = (Path(__file__).resolve().parents[1] / "workflows/pr-ci.yml").read_text()
GATE = textwrap.dedent(WORKFLOW.split("python3 -I - <<'PY'\n")[1].split("\n          PY")[0])


SHARDS = tuple(f"dart_{i}" for i in range(6))


class GateTest(unittest.TestCase):
    def check_gate(self, targets, passing, *, children=None, overrides=None, plan="success", ok=True):
        results = {
            job: {"result": "success" if job in passing else "skipped"}
            for job in ("format", "android", "ios", "linux", "macos", "windows")
        }
        for workflow, checks in (("android", (*SHARDS, "apk", "runtime")), ("ios", ("simulator", "device"))):
            outputs = dict.fromkeys(checks, "success") if workflow in passing else {}
            for key, result in (children or {}).items():
                if key not in checks:
                    continue
                if result is None:
                    outputs.pop(key, None)
                else:
                    outputs[key] = result
            results[workflow]["outputs"] = outputs
        for name, result in (overrides or {}).items():
            results[name]["result"] = result
        results["plan"] = {"result": plan, "outputs": {"targets": json.dumps(targets)}}
        proc = subprocess.run(
            [sys.executable, "-I", "-c", GATE], capture_output=True, text=True,
            env={"RESULTS": json.dumps(results)},
        )
        self.assertEqual(proc.returncode == 0, ok, proc.stderr)

    def test_expected_skips_and_full_build(self):
        self.check_gate(["format"], ["format"])
        self.check_gate(["format", "dart"], ["format", "android"])
        self.check_gate(["format", "dart", "android", "simulator"],
                        ["format", "android", "ios"])
        all_jobs = ["format", "android", "ios", "linux", "windows", "macos"]
        self.check_gate(all_jobs + ["dart", "simulator"], all_jobs)

    def test_missing_cancelled_failed(self):
        self.check_gate(["format"], ["format"], plan="failure", ok=False)
        self.check_gate(["format", "dart"], ["format"], ok=False)
        self.check_gate(["format", "dart", "simulator"], ["format", "android"], ok=False)
        for result in ("cancelled", "failure", "skipped"):
            self.check_gate(["format", "dart", "windows"], ["format", "android"],
                            overrides={"windows": result}, ok=False)

    def test_invalid_plans(self):
        for targets in ([], {}, "format", ["dart"], ["format", "android"],
                        ["format", "dart", "ios"], ["format", "dart", "unknown"],
                        ["format", "format"], ["format", None]):
            self.check_gate(targets, ["format", "android", "ios"], ok=False)

    def test_required_child_jobs(self):
        self.check_gate(["format", "dart", "simulator"], ["format", "android", "ios"],
                        children={"apk": "skipped", "runtime": "skipped", "device": "skipped"})
        for child in (*SHARDS, "apk", "runtime", "simulator", "device"):
            for result in (None, "skipped", "", "failure", "cancelled"):
                self.check_gate(["format", "dart", "android", "simulator", "ios"],
                                ["format", "android", "ios"], children={child: result}, ok=False)

    def test_shards_publish_distinct_success_outputs_after_testing(self):
        android = (Path(__file__).resolve().parents[1] / "workflows/android-apk.yml").read_text()
        self.assertIn("shard: [0, 1, 2, 3, 4, 5]", android)
        for i, name in enumerate(SHARDS):
            self.assertIn(f"{name}:\n        value: ${{{{ jobs.dart-gate.outputs.shard_{i} }}}}", android)
            self.assertIn(f"shard_{i}: ${{{{ steps.tests.outputs.shard_{i} }}}}", android)
        test_step = android.split("        id: tests\n")[1]
        self.assertLess(test_step.index("flutter test --no-pub"), test_step.index("shard_%s=success"))
        self.check_gate(["format", "dart"], ["format", "android"],
                        children={"dart_4": None}, ok=False)

    def test_merge_source_and_metadata(self):
        self.assertIn("source_sha: ${{ github.sha }}", WORKFLOW)
        self.assertIn("needs.plan.result == 'skipped' && 'Metadata only'", WORKFLOW)

    def test_ios_device_uses_only_idroid(self):
        ios = (Path(__file__).resolve().parents[1] / "workflows/ios.yml").read_text()
        self.assertNotIn("ipa_builder", ios)
        self.assertNotIn("build-device-macos", ios)
        self.assertNotIn("build_ios.sh device", ios)
        self.assertIn("if: inputs.simulator_only != true", ios)
        self.assertIn("uses: ./.github/workflows/ios-idroid.yml", ios)
        self.assertIn("inputs.build_simulator == true", ios)
        self.assertNotIn("runs-on: macos", ios)

    def test_simulator_uses_idroid_without_device_secrets(self):
        workflows = Path(__file__).resolve().parents[1] / "workflows"
        ios = (workflows / "ios.yml").read_text()
        simulator = ios.split("\n  build-simulator:\n")[1]
        self.assertIn("uses: ./.github/workflows/ios-idroid.yml", simulator)
        self.assertIn("simulator: true", simulator)
        self.assertIn("source_sha: *ios_ref", simulator)
        self.assertNotIn("secrets:", simulator)
        builder = (workflows / "ios-idroid.yml").read_text()
        self.assertIn("runs-on: ubuntu-24.04-arm", builder)
        self.assertIn("simulator) sdk=iphonesimulator; rust_target=aarch64-apple-ios-sim", builder)
        self.assertIn("device) sdk=iphoneos; rust_target=aarch64-apple-ios", builder)
        self.assertIn('bash scripts/build_ios.sh "$target"', builder)
        self.assertIn("name: novel-sound-ios-simulator-app", builder)
        self.assertIn("path: build/ios/iphonesimulator/Runner.app", builder)

    def test_gate_dependencies(self):
        self.assertIn("needs: [plan, format, android, ios, windows, macos, linux]", WORKFLOW)
        self.assertIn("if: always()", WORKFLOW)
        self.assertNotIn("secrets: inherit", WORKFLOW)
        self.assertNotIn("pull_request_target", WORKFLOW)
