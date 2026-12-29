#!/usr/bin/env python3
"""Plan PR jobs from the actual merge tree. Never used to select release artifacts."""

import json
import os
from pathlib import Path
import subprocess


PLATFORMS = {"android", "ios", "windows", "macos", "linux"}
FULL = PLATFORMS | {"format", "dart", "simulator"}
UI = {"android", "simulator"}
# Deliberately narrow. In particular, a Dart file may implement a native
# bridge or a database migration. Unknown paths need all platform checks.
UI_DIRS = (
    "lib/widgets/shelf/", "lib/widgets/home/", "lib/widgets/rank/",
    "lib/widgets/category/", "lib/widgets/search/", "lib/widgets/reader/",
)
UI_FILES = {
    "lib/widgets/audio/audio_subtitle_scroller.dart",
    "lib/widgets/audio/audio_subtitle_lines.dart",
    "lib/pages/reader/reader_page_selection_overlay.dart",
    "lib/pages/reader/reader_page_content.dart",
    "lib/pages/reader/reader_page_toc.dart",
    "lib/widgets/bookshelf_card.dart",
    "lib/widgets/settings/settings_presentation.dart",
    "lib/models/shelf_view_state.dart", "lib/services/shelf_view_store.dart",
    "lib/services/classic_shelf_layout.dart", "lib/services/shelf_projection.dart",
}
# These widgets also exercise the Windows-only HEIF decoder.
WINDOWS_IMAGE_UI = {
    "lib/widgets/reader/heif_illustration_provider.dart",
    "lib/widgets/reader/reader_downloaded_illustration.dart",
    "lib/widgets/reader/reader_ideas_sheet.dart",
    "lib/widgets/reader/reader_illustration.dart",
    "lib/widgets/shelf/shelf_cover_image.dart",
}
# Keep mobile UI checks and add desktop targets for platform-specific branches.
DESKTOP_UI = {
    "lib/pages/settings_page.dart": {"windows", "linux"},
    "lib/pages/library_page.dart": {"windows"},
    "lib/pages/library_classic_header.dart": {"windows", "linux"},
    "lib/pages/library_classic_views.dart": {"windows"},
    "lib/pages/library_shelf_chrome.dart": {"windows", "macos"},
    "lib/pages/library_shelf_views.dart": {"windows"},
    "lib/widgets/home/classic_home_continue_row.dart": {"windows"},
    "lib/widgets/reader/reader_appearance_sheet.dart": {"linux"},
    "lib/widgets/reader/settings/reader_more_settings_sheet.dart": {"linux"},
    "lib/widgets/reader/reader_structured_blocks.dart": {"windows", "macos"},
}
# Explicit ownership only. Changes to the planner, shared gate, shared native
# build inputs or unfamiliar workflows/scripts still require every platform.
PLATFORM_INPUTS = {
    "android": {
        ".github/workflows/android-apk.yml", "scripts/verify_android_apk.py",
        "scripts/android_update_metadata.py", "scripts/check_native_alignment.cjs",
    },
    "ios": {
        ".github/workflows/ios.yml", ".github/workflows/ios-idroid.yml",
        "scripts/prepare_ios_core.sh", "scripts/build_ios.sh",
    },
    "windows": {
        ".github/workflows/windows.yml", "scripts/build_windows.ps1",
        "scripts/build_windows_installer.ps1", "scripts/prepare_flutter_windows.ps1",
        "scripts/prepare_windows_media.ps1", "scripts/prepare_windows_plugins.ps1",
        "scripts/collect_windows_licenses.py", "scripts/verify_windows_media.py",
    },
    "macos": {
        ".github/workflows/macos.yml", ".github/actions/apple-pr/action.yml",
        "scripts/build_macos.sh", "scripts/prepare_macos_core.sh",
        "scripts/verify_macos_bundle.py", "scripts/smoke_macos_core.py",
        "scripts/smoke_macos_launch.py",
    },
    "linux": {".github/workflows/linux.yml", "scripts/build_linux_package.sh"},
}
# Format runs .github/tests. Dedicated PR workflows retain their own triggers.
NO_APP_BUILD = {
    ".github/workflows/format.yml", ".github/workflows/pr-history.yml",
    ".github/workflows/release.yml", ".github/workflows/update-checks.yml",
    ".github/workflows/ios-plugin-verify.yml", ".github/workflows/plugin-host.yml",
    ".github/workflows/epub-paging.yml", ".github/workflows/native-crypto.yml",
    "scripts/check_pr_history.py", "scripts/sync_release_paths.py",
    "scripts/measure_mumu_listening.ps1", "scripts/dump_ui.py",
    "scripts/format_all.cjs", "scripts/format_all.sh", "scripts/format_all.ps1",
    "test/publish_release_test.py", "test/release_workflow_test.py",
    "test/verify_android_apk_test.py", "test/pr_history_guard_test.py",
    "test/build_rust_backend_scripts_test.cjs",
}
DOC_DIRS = ("docs/", ".github/ISSUE_TEMPLATE/", ".github/pr-assets/", ".github/screenshots/")


def targets_for(path):
    if path in NO_APP_BUILD or (Path(path).parent == Path(".github/tests") and Path(path).match("test_*.py")):
        return set()
    if path.startswith(DOC_DIRS) or path in {"README.md", "CONTRIBUTING.md", "DEVELOPMENT.md", "IOS.md"}:
        return set()
    if path.endswith(".md") and (path.startswith("lib/") or Path(path).parent == Path(".github")):
        return set()
    # Every app or platform build retains analysis and the complete Flutter test suite.
    common = {"dart"}
    for platform, inputs in PLATFORM_INPUTS.items():
        if path in inputs:
            return common | {platform}
    if path == "scripts/ci_plugin_host.sh":
        return common | {"android", "macos"}
    if path in {"scripts/test_quick.sh", "scripts/check_line_budget.sh"}:
        return common
    root, _, name = path.partition("/")
    if root in PLATFORMS and name:
        return common | {root}
    if path.startswith("packaging/arch/") or path == "LINUX.md":
        return common | {"linux"}
    if path.startswith("test/") and path.endswith(".dart"):
        # Real platform regressions (including Windows portable mode) need
        # their original runners. Only trim well-known widget/unit tests.
        if name in {
            "detail_page_test.dart", "library_backup_page_groups_test.dart",
            "cue_index_test.dart", "reader_joined_scroll_anchor_test.dart",
            "classic_shelf_ui_test.dart",
            "settings_player_layout_test.dart", "audio_inline_subtitle_test.dart",
            "reader_chapter_layout_test.dart", "reader_first_page_preview_test.dart",
            "reader_selection_overlay_test.dart", "reader_toc_test.dart",
        } or name.startswith(
            ("library_shelf_", "shelf_", "bookshelf_", "home_")
        ):
            return common
    if path.endswith(".dart"):
        if path.endswith(("_bridge.dart", "_channel.dart", "_ffi.dart")):
            return FULL
        if path.startswith((
            "lib/widgets/desktop_", "lib/pages/desktop_", "lib/widgets/reader/desktop_",
            "lib/pages/reader/reader_page_desktop",
        )):
            return common | {"windows", "macos", "linux"}
        if path == "lib/widgets/reader/reader_epub_surface.dart":
            return FULL
        if path in DESKTOP_UI:
            return common | UI | DESKTOP_UI[path]
        if path in WINDOWS_IMAGE_UI:
            return common | UI | {"windows"}
        if path in UI_FILES or path.startswith(UI_DIRS + (
            "lib/pages/library_shelf_", "lib/pages/library_classic_",
        )):
            return common | UI
    return FULL


def plan(paths, labels=()):
    targets = {"format"}
    if not paths:
        return FULL.copy()
    for path in paths:
        targets.update(targets_for(path))
    for label in labels:
        label = label.casefold()
        if label == "ci:full":
            return FULL.copy()
        if label in {"ci:" + platform for platform in PLATFORMS}:
            targets.update(("dart", label[3:]))
    if "ios" in targets:
        targets.add("simulator")
    return targets


def changed_paths(pr):
    # HEAD is GitHub's synthetic merge. Both parents are in a depth-2
    # checkout. Comparing trees avoids path-filter limits and API pagination.
    base, head = pr["base"]["sha"], pr["head"]["sha"]
    parents = subprocess.check_output(
        ["git", "show", "-s", "--format=%P", "HEAD"], text=True
    ).split()
    if parents != [base, head]:
        return []
    raw = subprocess.check_output([
        "git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD", "--"
    ])
    return [os.fsdecode(p) for p in raw.split(b"\0") if p]


def main():
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    pr = event.get("pull_request")
    paths = []
    if pr:
        try:
            paths = changed_paths(pr)
        except (KeyError, OSError, subprocess.CalledProcessError):
            print("::warning::Cannot verify merge diff. Selecting every platform.")
    labels = [item["name"] for item in pr["labels"]] if pr else []
    selected = plan(paths, labels)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("targets=" + json.dumps(sorted(selected)), file=out)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print("## PR 检查范围", file=out)
        print(os.environ["SCOPE_MODE"], file=out)
        print(f"\n比较路径数：{len(paths)}" if paths else "\n未取得可靠差异，执行全量检查。", file=out)
        print("\n| 检查 | 计划 |\n|---|---|", file=out)
        for target in sorted(FULL):
            print(f"| {target} | {'运行' if target in selected else '跳过'} |", file=out)


if __name__ == "__main__":
    main()
