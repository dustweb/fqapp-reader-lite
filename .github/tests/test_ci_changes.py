import importlib.util
import json
import re
from pathlib import Path
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/ci_changes.py"
SPEC = importlib.util.spec_from_file_location("ci_changes", SCRIPT)
ci = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ci)


class ScopeTest(unittest.TestCase):
    def test_docs_and_bundled_files(self):
        self.assertEqual(ci.plan(["README.md", "docs/help.md"]), {"format"})
        self.assertIn("linux", ci.plan(["LINUX.md"]))
        for path in ("LICENSE", "assets/config/config.json", "assets/licenses/wenku8/PORTING.md",
                     "assets/shaders/page.frag", "pubspec.lock", "lib/main.dart",
                     "lib/services/shelf_store.dart", "native/core.rs",
                     ".github/workflows/pr-ci.yml", "scripts/ci_changes.py",
                     ".github/workflows/unrecognized.yml", "scripts/build_plugin_host.cjs",
                     "scripts/new_helper.ps1", "unknown"):
            self.assertEqual(ci.plan([path]), ci.FULL, path)
        self.assertEqual(ci.plan([]), ci.FULL)

    def test_platform_workflows_and_tools(self):
        for platform, inputs in ci.PLATFORM_INPUTS.items():
            expected = {"format", "dart", platform}
            if platform == "ios":
                expected.add("simulator")
            for path in inputs:
                self.assertEqual(ci.plan([path]), expected, path)
        self.assertEqual(ci.plan([".github/workflows/android-apk.yml", ".github/workflows/windows.yml",
                                  ".github/workflows/release.yml", "scripts/verify_macos_bundle.py"]),
                         {"format", "dart", "android", "windows", "macos"})
        self.assertEqual(ci.plan(["scripts/ci_plugin_host.sh"]), {"format", "dart", "android", "macos"})
        self.assertEqual(ci.plan(["scripts/test_quick.sh"]), {"format", "dart"})
        self.assertEqual(ci.plan([".github/workflows/linux.yml", "pubspec.lock"]), ci.FULL)

    def test_non_build_workflows_and_measurement(self):
        for path in (".github/workflows/pr-history.yml", ".github/workflows/format.yml",
                     ".github/workflows/release.yml", ".github/tests/test_release_ios.py",
                     ".github/workflows/ios-plugin-verify.yml", "scripts/measure_mumu_listening.ps1",
                     "scripts/dump_ui.py", "test/pr_history_guard_test.py"):
            self.assertEqual(ci.plan([path]), {"format"}, path)
            self.assertEqual(ci.plan([path], ["ci:full"]), ci.FULL)
        self.assertEqual(ci.plan(["test/detail_page_test.dart", "test/library_backup_page_groups_test.dart"]),
                         {"format", "dart"})
        self.assertEqual(ci.plan(["test/comment_image_decode_test.dart"]), ci.FULL)

    def test_cross_platform_ui(self):
        mobile = {"format", "dart", "android", "simulator"}
        for path, extra in (
            ("lib/pages/settings_page.dart", {"windows", "linux"}),
            ("lib/pages/library_shelf_chrome.dart", {"windows", "macos"}),
            ("lib/pages/library_shelf_views.dart", {"windows"}),
            ("lib/pages/library_classic_header.dart", {"windows", "linux"}),
            ("lib/widgets/reader/reader_appearance_sheet.dart", {"linux"}),
        ):
            self.assertEqual(ci.plan([path]), mobile | extra, path)
        self.assertEqual(ci.plan(["lib/pages/settings_page.dart", "lib/pages/library_shelf_chrome.dart"]),
                         mobile | {"windows", "macos", "linux"})

    def test_unbundled_docs(self):
        for path in ("DEVELOPMENT.md", ".github/PR-CI.md", ".github/issue-521-validation.md",
                     "lib/widgets/reader/PORTING.md"):
            self.assertEqual(ci.plan([path]), {"format"}, path)

    def test_windows_image_widgets(self):
        for name in ("reader/heif_illustration_provider", "reader/reader_illustration",
                     "reader/reader_downloaded_illustration", "reader/reader_ideas_sheet",
                     "shelf/shelf_cover_image"):
            self.assertEqual(ci.plan([f"lib/widgets/{name}.dart"]),
                             {"format", "dart", "android", "simulator", "windows"}, name)
        for name in ("new_bridge", "desktop_new_bridge", "new_channel", "new_ffi"):
            self.assertEqual(ci.plan([f"lib/widgets/reader/{name}.dart"]), ci.FULL)

    def test_base_edits_and_concurrency(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/pr-ci.yml").read_text()
        self.assertIn("edited", workflow.split("merge_group:")[0])
        self.assertIn("github.event.action != 'edited' || github.event.changes.base.ref.from", workflow)
        self.assertIn("github.event.action == 'edited' && !github.event.changes.base.ref.from", workflow)
        self.assertIn("github.run_id || github.event.pull_request.number", workflow)

    def test_only_supported_label_events_share_the_pr_concurrency_group(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/pr-ci.yml").read_text()
        labels = {"ci:full"} | {"ci:" + platform for platform in ci.PLATFORMS}
        arrays = re.findall(r"contains\(fromJSON\('([^']+)'\), github.event.label.name\)", workflow)
        self.assertEqual(len(arrays), 2)
        for raw in arrays:
            self.assertEqual(set(json.loads(raw)), labels)
        self.assertIn("github.event.label && !contains(", workflow)
        self.assertIn("github.event.label == null || contains(", workflow)
        self.assertNotIn("startsWith(github.event.label.name", workflow)
        self.assertEqual(ci.plan(["README.md"], ["ci:skip", "ci:ios-extra"]), {"format"})

    def test_ui_and_mixed_paths(self):
        ui = [
            "lib/pages/library_shelf_folders.dart", "lib/widgets/shelf/cover.dart",
            "test/library_shelf_groups_test.dart", "test/settings_player_layout_test.dart",
        ]
        self.assertEqual(ci.plan(ui), {"format", "dart", "android", "simulator"})
        self.assertEqual(ci.plan(ui + ["windows/runner/main.cpp"]),
                         ci.plan(ui) | {"windows"})
        self.assertEqual(ci.plan(ui + ["pubspec.yaml"]), ci.FULL)
        self.assertEqual(ci.plan(["lib/widgets/desktop_video_chrome.dart"]),
                         {"format", "dart", "windows", "linux", "macos"})
        self.assertEqual(ci.plan(["test/shelf_grid_test.dart"]), {"format", "dart"})

    def test_nested_widget_exceptions(self):
        self.assertEqual(ci.plan(["lib/widgets/reader/desktop_reader_top_bar.dart"]),
                         {"format", "dart", "windows", "linux", "macos"})
        self.assertEqual(ci.plan(["lib/widgets/reader/reader_epub_surface.dart"]), ci.FULL)
        self.assertEqual(ci.plan(["lib/widgets/audio/audio_subtitle_scroller.dart",
                                  "test/audio_inline_subtitle_test.dart"]),
                         {"format", "dart", "android", "simulator"})

    def test_platform_labels_are_additive(self):
        for platform in ci.PLATFORMS:
            paths = [platform + "/src/file"]
            expected = {"format", "dart", platform}
            if platform == "ios":
                expected.add("simulator")
            self.assertEqual(ci.plan(paths), expected)
            self.assertEqual(ci.plan(["README.md"], ["ci:" + platform]), expected)
            self.assertEqual(ci.plan(paths, ["ci:skip", "ci:android"]), expected | {"android"})
        self.assertEqual(ci.plan(["README.md"], ["ci:full"]), ci.FULL)
        self.assertEqual(ci.plan(["README.md"], ["CI:Full"]), ci.FULL)

    @patch.object(ci.subprocess, "check_output")
    def test_renames_both_sides_and_unverified_merge(self, run):
        pr = {"base": {"sha": "a"}, "head": {"sha": "b"}}
        run.side_effect = ["a b\n", b"ios/old\0docs/new\nname\0", "a c\n"]
        self.assertEqual(ci.changed_paths(pr), ["ios/old", "docs/new\nname"])
        self.assertIn("--no-renames", run.call_args.args[0])
        self.assertEqual(ci.plan(ci.changed_paths(pr)), ci.FULL)
