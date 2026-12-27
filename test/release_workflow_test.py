"""Exercise release.yml with local fixtures. All GitHub reads are simulated."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from unittest.mock import patch
import zipfile

WORKFLOW = (Path(__file__).resolve().parents[1] / '.github/workflows/release.yml').read_text()
OLD, NEW = 'a' * 40, 'b' * 40


def step(name):
    block = WORKFLOW.split('      - name: ' + name + '\n', 1)[1].split('\n      - ', 1)[0]
    return textwrap.dedent(re.split(r'^ {0,9}\S', block.split('        run: |\n', 1)[1], flags=re.M)[0])


class ResolverTest(unittest.TestCase):
    def test_all_preview_writers_preserve_pending_publications(self):
        signing = (Path(__file__).resolve().parents[1] /
                   '.github/workflows/windows-portable-sign.yml').read_text()
        # Shared lock holders must not evict a newer pending publication
        # when a slower fallback, recovery or Windows upload queues after it.
        for workflow, job, group in (
            (WORKFLOW, 'release', "release-assets-${{ inputs.tag || 'preview' }}"),
            (WORKFLOW, 'recover-preview', 'release-assets-preview'),
            (signing, 'sign', "format('release-assets-{0}', inputs.release_tag)"),
            (signing, 'publish-preview-pack', 'release-assets-preview'),
        ):
            with self.subTest(job=job):
                block = re.split(r'^  \S', workflow.split(f'\n  {job}:\n', 1)[1],
                                 maxsplit=1, flags=re.M)[0]
                lock = re.search(r'^    concurrency:\n((?:      .*\n)+)', block, re.M)
                self.assertIsNotNone(lock)
                self.assertIn(group, lock[1])
                self.assertIn('      queue: max\n', lock[1])
                self.assertNotIn('cancel-in-progress: true', lock[1])

    def resolve(self, files, event='workflow_dispatch', delayed=False):
        lookups = 0

        def fake_gh(args, **kwargs):
            nonlocal lookups
            self.assertEqual(args[:2], ['gh', 'api'])
            path = args[2]
            if '/commits?' in path:
                value = ([{'sha': NEW, 'parents': [{'sha': OLD}]}, {'sha': OLD}]
                         if path.endswith('&page=1') else [])
            elif '/compare/' in path:
                value = {'status': 'ahead'}
                if files is not None:
                    value['files'] = files
            elif '/actions/workflows/' in path:
                android = '/android-apk.yml/' in path
                if android:
                    lookups += 1
                sha = OLD if android and (not delayed or lookups == 1) else NEW
                value = {'workflow_runs': [dict(head_branch='master', event='push',
                           head_sha=sha, id=1 if sha == OLD else 2, status='completed',
                           conclusion='success')]}
            else:
                self.fail(path)
            return subprocess.CompletedProcess(args, 0, json.dumps(value), '')

        script = step('Resolve all three build runs for this release').split(
            "python3 - <<'PY'\n", 1)[1].split('\nPY\n')[0]
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'outputs'
            with patch.dict(os.environ, GITHUB_REPOSITORY='fixture/repo', GITHUB_OUTPUT=str(output),
                            GITHUB_EVENT_NAME=event), patch('subprocess.run', fake_gh), \
                    patch('time.sleep', side_effect=[None]), patch('builtins.print'):
                exec(compile(script, 'release.yml', 'exec'), {})
            return dict(line.split('=', 1) for line in output.read_text().splitlines())

    def test_wait_for_unlisted_tip_instead_of_using_old_success(self):
        result = self.resolve([{'filename': 'android/app/build.gradle.kts'}], 'push', True)
        self.assertEqual(result['android_sha'], NEW)
        self.assertEqual(result['android_id'], '2')

    def test_rename_out_of_watched_tree_blocks_reuse(self):
        with self.assertRaises(SystemExit):
            self.resolve([{'status': 'renamed', 'previous_filename': 'lib/main.dart',
                           'filename': 'docs/old.dart'}])

    def test_missing_or_truncated_compare_blocks_reuse(self):
        for files in (None, [{}], [{'filename': 'docs/a'}] * 300):
            with self.subTest(files=str(files)[:30]), self.assertRaises(SystemExit):
                self.resolve(files)

    def test_unwatched_changes_reuse_nearest_android(self):
        result = self.resolve([{'filename': 'lib/docs/example.md'}, {'filename': 'windows/a.cpp'}], 'push')
        self.assertEqual(result['android_sha'], OLD)
        self.assertEqual(result['windows_sha'], NEW)


@unittest.skipUnless(shutil.which('bash') and shutil.which('sha256sum'), 'Linux release tooling')
class ArtifactTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    @staticmethod
    def checksum(path):
        return f'{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n'

    def check(self, script, **env):
        return subprocess.run(['bash', '-euc', 'set -o pipefail\n' + script], cwd=self.root,
                              env=dict(PATH=os.environ['PATH'], **env), capture_output=True, text=True)

    def test_linux_sums_must_cover_both_archives(self):
        script = step('Assemble and verify release assets').split('# Linux:', 1)[1].split(
            '\n', 1)[1].split('python3 - "$linux_package"', 1)[0]
        linux = self.root / 'artifacts/linux'
        linux.mkdir(parents=True)
        for name in ('fqapp-1.0.9-1-x86_64.pkg.tar.zst', 'fqapp-bundle.tar.zst', 'fqapp-source.tar.zst'):
            (linux / name).write_bytes(b'fixture')
        (linux / 'build-manifest.txt').write_text(f'source_commit={NEW}\n')
        lines = [self.checksum(p) for p in linux.iterdir()]
        sums = linux / 'SHA256SUMS'
        sums.write_text(''.join(lines))
        result = self.check(script, base_version='1.0.9', LINUX_SHA=NEW)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        sums.write_text(''.join(line for line in lines if 'bundle' not in line))
        self.assertNotEqual(self.check(script, base_version='1.0.9', LINUX_SHA=NEW).returncode, 0)

    def test_ios_sums_must_identify_the_actual_ipa(self):
        script = 'gh() { return 0; }\n' + step('Download and verify optional iOS artifacts')
        package = self.root / 'artifacts/ios/package'
        package.mkdir(parents=True)
        ipa = package / 'fqapp-1.0.9+123-ios-unsigned.ipa'
        with zipfile.ZipFile(ipa, 'w') as archive:
            archive.writestr('Payload/Runner.app/Runner', b'sample')
            archive.writestr('Payload/Runner.app/Info.plist', plistlib.dumps(
                dict(CFBundleShortVersionString='1.0.9', CFBundleVersion='123')))
        sums = package / (ipa.name + '.sha256')
        sums.write_text(self.checksum(ipa))
        env = dict(PUBSPEC_VERSION='1.0.9+123', GITHUB_RUN_ID='123')
        result = self.check(script, **env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        other = package / 'other.ipa'
        other.write_bytes(b'other')
        sums.write_text(self.checksum(other))
        self.assertNotEqual(self.check(script, **env).returncode, 0)

    def test_preview_notes_target_new_commit_and_published_base(self):
        script = step('Publish the rolling preview release').split(
            'cat android-update.txt >> notes.md\n', 1)[1].split('# Stage a private draft', 1)[0]
        stub = """
        git() { [[ $1 == rev-parse ]]; }
        gh() {
          if [[ $2 == */releases/latest ]]; then echo v1.0.9; return; fi
          [[ "$*" == *"tag_name=preview-$SHA "* && "$*" == *"previous_tag_name=v1.0.9 "* ]] || return 1
          echo "compare/v1.0.9...preview-$SHA"
        }
        """
        result = self.check(stub + script, SHA=NEW, GITHUB_REPOSITORY='fixture/repo')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / 'notes.md').read_text().strip(), 'compare/v1.0.9...' + NEW)
