"""Stateful GitHub release/refs simulator. Never contacts a live repository."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts import publish_release as publisher
from scripts.android_update_metadata import check_apk_size

OLD, NEW = 'a' * 40, 'b' * 40


class LookupTest(unittest.TestCase):
    @patch.dict(os.environ, GITHUB_REPOSITORY='fixture/repo')
    @patch('subprocess.run')
    def test_only_explicit_404_is_absent(self, run):
        for error in ('gh: HTTP 500', 'gh: Forbidden (HTTP 403)', 'network unavailable'):
            run.return_value = subprocess.CompletedProcess(['gh'], 1, '', error)
            with self.assertRaises(subprocess.CalledProcessError), patch('builtins.print'):
                publisher.api('releases/tags/preview', optional=True)
        run.return_value = subprocess.CompletedProcess(['gh'], 1, '', 'gh: Not Found (HTTP 404)')
        self.assertIsNone(publisher.api('releases/tags/preview', optional=True))
        run.return_value = subprocess.CompletedProcess(['gh'], 0, 'null', '')
        with self.assertRaises(ValueError):
            publisher.api('releases/tags/preview', optional=True)


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(directory.name)
        self.ref = OLD
        self.formal = NEW
        self.status = 'ahead'
        self.old = dict(id=1, prerelease=True, draft=False, tag_name='preview',
                        name='previous', body='old notes', target_commitish=OLD,
                        assets=[dict(id=3, name='app-arm64-v8a-release.apk', size=42,
                                     state='uploaded', digest='sha256:' + 'a' * 64)])
        self.new = {}
        self.faults = set()
        self.removed_assets = []
        self.files = {}
        for mock in (patch.dict(os.environ, GITHUB_RUN_ID='123', GITHUB_RUN_ATTEMPT='1',
                                RELEASE_TITLE='fixture', BASE_VERSION='1.0.9',
                                ANDROID_SHA=NEW, ANDROID_RUN='123'),
                     patch.object(publisher, 'api', self.api), patch('builtins.print'),
                     patch.object(publisher, 'upload', self.upload),
                     patch.object(subprocess, 'check_output', side_effect=lambda args, **kw: OLD if args[1] == 'rev-list' else ''),
                     patch.object(subprocess, 'run', self.push), patch.object(publisher.time, 'sleep')):
            mock.start()
            self.addCleanup(mock.stop)
        Path('out').mkdir()
        for abi in ('arm64-v8a', 'armeabi-v7a'):
            name = f'app-{abi}-release.apk'
            self.files[name] = dict(size=42, sha256=hashlib.sha256(bytes(42)).hexdigest())
            Path('out', name).write_bytes(bytes(42))
            Path('android-code-' + abi).write_text('123')

    def upload(self, endpoint, name):
        self.assertEqual(endpoint, 'releases/2')
        if 'edit during upload' in self.faults:
            self.new['body'] += 'manual changes'
        digest = hashlib.sha256(bytes(42)).hexdigest()
        asset = dict(id=100 + len(self.new['assets']), name=name, state='uploaded', size=42,
                     digest='sha256:' + ('b' * 64 if 'digest' in self.faults else digest))
        self.new['assets'].append(asset)
        return asset.copy()

    def push(self, args, **kwargs):
        self.assertIn('--force-with-lease=refs/tags/preview:' + self.ref, args)
        target = args[-1].split(':')[0]
        if 'push' in self.faults or ('rollback' in self.faults and target == OLD):
            raise subprocess.CalledProcessError(1, 'git')
        self.ref = target

    def api(self, path, method='GET', data=None, *, optional=False):
        if 'api down' in self.faults or ('outage' in self.faults and self.old.get('draft')):
            raise subprocess.CalledProcessError(1, 'gh')
        if path.startswith('releases?'):
            return [r.copy() for r in (self.old, self.new) if r]
        if path == 'git/refs' and method == 'POST':
            self.assertIsNone(self.ref)
            self.ref = data['sha']
            return {}
        if path == 'git/ref/tags/preview':
            return dict(object=dict(type='commit', sha=self.ref)) if self.ref else None
        if path == 'releases/tags/v1.0.9':
            if 'duplicate' in self.faults:
                return dict(id=8, draft=False, tag_name='v1.0.9')
            return None
        if path.startswith('releases/assets/'):
            self.assertEqual(method, 'DELETE')
            asset_id = int(path.split('/')[-1])
            asset, = [a for a in self.old['assets'] if a.get('id') == asset_id]
            self.assertEqual((asset['state'], asset['size']), ('starter', 0))
            self.assertFalse(self.old['draft'])
            self.removed_assets.append(asset_id)
            if 'delete ignored' not in self.faults:
                self.old['assets'].remove(asset)
            return None
        if path == 'releases/tags/preview':
            if 'lookup' in self.faults:
                raise subprocess.CalledProcessError(1, 'gh')
            return next((r for r in (self.old, self.new) if r and not r['draft']
                         and r['tag_name'] == 'preview'), None)
        if path.startswith('compare/'):
            return {'status': self.status}
        if path == 'releases/generate-notes':
            return {'body': '## Changes'}
        if path == 'releases':
            self.new.update(data, id=2, assets=[])
            return self.new
        if path.startswith('commits/'):
            return {'sha': self.formal}
        release = {'releases/2': self.new, 'releases/1': self.old}[path]
        if method == 'DELETE':
            release.clear()
        if method == 'PATCH':
            if release is self.new and 'move before retry' in self.faults:
                self.faults.remove('move before retry')
                self.formal = OLD
                raise subprocess.TimeoutExpired('gh', 45)
            if release is self.new and 'publish' in self.faults:
                raise subprocess.CalledProcessError(1, 'gh')
            release.update(data)
            if release is self.old and not data['draft'] and 'lost rollback response' in self.faults:
                self.assertFalse(getattr(self, 'restored', False))
                self.restored = True
                raise subprocess.TimeoutExpired('gh', 45)
            if release is self.new and not data['draft']:
                self.published = True
                if 'moved at patch' in self.faults:
                    self.formal = OLD
                if 'missing after patch' in self.faults:
                    release['assets'].pop()
                if 'unreadable' in self.faults:
                    self.faults.add('api down')
            if not data['draft'] and data['tag_name'] == 'preview' and not self.ref:
                self.ref = data['target_commitish']
            if release is self.new and 'lost response' in self.faults:
                raise subprocess.CalledProcessError(1, 'gh')
        return release

    def stage(self, tag='preview'):
        if tag == 'preview':
            publisher.prepare(NEW)
        self.marker = publisher.generate('1.0.9', tag, NEW, '123')
        Path('notes.md').write_text(self.marker)
        Path('out/VALIDATION.md').write_text(self.marker)
        publisher.stage(tag, NEW, self.files, self.marker)
        self.assertTrue(self.new['draft'])

    def publish(self, tag='preview'):
        publisher.publish(tag, NEW, self.files, self.marker)

    def test_swap_and_windows_transfer_boundary(self):
        self.stage()
        self.publish()
        self.assertEqual(self.ref, NEW)
        self.assertFalse(self.new['draft'])
        self.assertEqual(self.old['assets'][0]['id'], 3)
        publisher.finish()
        self.assertFalse(self.old)

    def test_failed_upload_verification_preserves_preview(self):
        self.faults.add('digest')
        with self.assertRaises(ValueError):
            self.stage()
        self.assertFalse(self.old['draft'])
        self.assertFalse(self.new)

    def test_incomplete_metadata(self):
        self.stage()
        meta = json.loads(self.marker.split(' ', 2)[2][:-4])
        for key in ('tag', 'version', 'revision', 'run', 'parents', 'assets'):
            incomplete = {k: v for k, v in meta.items() if k != key}
            with self.assertRaisesRegex(ValueError, 'V2 metadata'):
                publisher.stage('preview', NEW, self.files,
                                '<!-- fqapp-android-v2 ' + json.dumps(incomplete) + ' -->')

    @patch.dict(os.environ, GITHUB_EVENT_NAME='workflow_dispatch')
    def test_stale_or_unrelated(self):
        for self.status in ('behind', 'diverged'):
            with self.assertRaises(ValueError):
                publisher.prepare(NEW)
        self.assertEqual(self.ref, OLD)

    @patch.dict(os.environ, GITHUB_EVENT_NAME='push')
    def test_late_ios_fallback_cannot_replace_newer_preview(self):
        self.stage()
        self.publish()
        publisher.finish()
        # The older push acquires the publication lock in a new workspace.
        Path('preview-state.json').unlink()
        Path('previous-id.txt').unlink()
        self.status = 'behind'
        publisher.prepare(OLD)
        self.assertFalse(Path('preview-state.json').exists())
        self.assertFalse(Path('previous-id.txt').exists())
        self.assertEqual(self.ref, NEW)
        self.assertFalse(self.new['draft'])
        self.status = 'diverged'
        with self.assertRaisesRegex(ValueError, 'divergent'):
            publisher.prepare(OLD)

    def test_lookup_error_is_not_first_release(self):
        self.faults.add('lookup')
        with self.assertRaises(subprocess.CalledProcessError):
            publisher.prepare(NEW)
        self.assertEqual(self.ref, OLD)

    def test_first_publish_failure_does_not_push(self):
        self.ref = None
        self.old.clear()
        self.stage()
        self.faults.add('publish')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertIsNone(self.ref)

    def test_recovery_reports_withdrawn_first_preview_without_deleting_it(self):
        self.ref = None
        self.old.clear()
        self.stage()
        self.faults.add('missing after patch')
        with self.assertRaises(publisher.PublicationMismatch):
            self.publish()
        for allow_create in (False, True):
            with self.assertRaisesRegex(ValueError, 'releases/2'):
                publisher.recover_pending(allow_create=allow_create)
            self.assertTrue(self.new['draft'])
            self.assertEqual(self.new['tag_name'], 'preview')
            self.assertEqual(self.ref, NEW)

    def test_recovery_refuses_orphan_tag_or_missing_ref_without_journal(self):
        self.ref = None
        with self.assertRaisesRegex(ValueError, 'disagree'):
            publisher.recover_pending(allow_create=True)
        self.assertIsNone(self.ref)
        self.old.clear()
        self.ref = OLD
        with self.assertRaisesRegex(ValueError, 'disagree'):
            publisher.recover_pending()
        self.assertEqual(self.ref, OLD)

    def test_changed_release(self):
        self.stage()
        self.old['id'] = 8
        with self.assertRaises(ValueError):
            self.publish()
        self.assertFalse(self.new)

    def test_failed_push_needs_no_second_push(self):
        self.stage()
        self.faults.add('push')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)

    def test_rollback_preserves_approval(self):
        self.stage()
        self.faults.add('publish')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)
        self.assertEqual(self.old['assets'][0]['id'], 3)

    def interrupted(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertTrue(self.old['draft'])
        self.faults.clear()
        publisher.prepare(NEW)
        self.assertEqual(self.ref, OLD)
        self.assertFalse(self.old['draft'])
        self.assertFalse(self.new)

    def test_resume_after_outage(self):
        self.stage()
        self.faults.add('outage')
        self.interrupted()

    def test_resume_after_rollback_failure(self):
        self.stage()
        self.faults.update(('publish', 'rollback'))
        self.interrupted()

    def test_lost_publish_response(self):
        self.stage()
        self.faults.add('lost response')
        self.publish()
        self.assertFalse(self.new['draft'])
        self.assertEqual(self.ref, NEW)

    def test_lost_rollback_response(self):
        self.stage()
        self.faults.update(('publish', 'lost rollback response'))
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertTrue(self.restored)
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)
        self.assertFalse(self.new)

    def test_unrelated_untagged_draft(self):
        self.new.update(id=8, tag_name=None, draft=True, prerelease=True)
        publisher.recover_pending()
        self.assertTrue(self.new['draft'])

    def test_edit_during_upload_preserves_private_draft(self):
        self.faults.add('edit during upload')
        with self.assertRaisesRegex(ValueError, 'release notes changed'):
            self.stage()
        self.assertTrue(self.new['draft'])
        self.assertFalse(self.old['draft'])

    def test_replaced_asset_is_not_owned_even_with_identical_content(self):
        def replace(endpoint, name):
            receipt = self.upload(endpoint, name)
            self.new['assets'][-1]['id'] += 1000
            return receipt
        with patch.object(publisher, 'upload', replace), self.assertRaises(ValueError):
            self.stage()
        self.assertTrue(self.new['draft'])
        self.assertTrue(self.new['assets'])

    def test_changed_asset_during_staging_is_retained(self):
        def change(endpoint, name):
            receipt = self.upload(endpoint, name)
            self.new['assets'][-1]['digest'] = 'sha256:' + 'f' * 64
            return receipt
        with patch.object(publisher, 'upload', change), self.assertRaises(publisher.PublicationMismatch):
            self.stage()
        self.assertTrue(self.new['draft'])

    def test_unconfirmed_upload_is_not_deleted(self):
        def lost_response(endpoint, name):
            self.upload(endpoint, name)
            raise TimeoutError()
        with patch.object(publisher, 'upload', lost_response), self.assertRaises(TimeoutError):
            self.stage()
        self.assertTrue(self.new['draft'])

    def test_extra_preview_draft_blocks_recovery_before_any_write(self):
        self.stage()
        self.faults.update(('publish', 'rollback'))
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.assertEqual(self.ref, NEW)
        self.assertTrue(self.old['draft'] and self.new['draft'])

        def read(path, method='GET', **kwargs):
            self.assertEqual(method, 'GET')
            result = self.api(path, method, **kwargs)
            if path.startswith('releases?'):
                result.append(dict(id=99, tag_name='preview', draft=True, prerelease=True))
            return result
        with patch.object(publisher, 'api', read), patch.object(subprocess, 'run') as push:
            with self.assertRaisesRegex(ValueError, 'Inspect private preview drafts'):
                publisher.recover_pending()
            push.assert_not_called()

    def test_unclaimed_stage_is_retained(self):
        self.stage()
        publisher.prepare(NEW)
        self.assertTrue(self.new['draft'])
        self.assertFalse(self.old['draft'])

    def test_interrupted_finish(self):
        self.stage()
        self.publish()
        publisher.prepare(NEW)
        self.assertFalse(self.old)
        self.assertFalse(self.new['draft'])

    def test_recovery_keeps_backup_if_asset_changed(self):
        self.stage()
        self.publish()
        self.new['assets'].pop()
        with self.assertRaises(ValueError):
            publisher.prepare(NEW)
        self.assertTrue(self.old['draft'])

    def test_windows_optional_assets_do_not_block_cleanup(self):
        self.stage()
        self.publish()
        self.new['assets'].append(dict(name='fqapp-windows-portable-v1.0.9.zip', size=12,
                                       state='uploaded'))
        publisher.finish()
        self.assertFalse(self.old)

    def test_partial_inventory(self):
        self.stage()
        self.new['assets'].pop()
        with self.assertRaises(ValueError):
            self.publish()
        self.assertFalse(self.old['draft'])

    def test_moved_formal_tag(self):
        self.stage('v1.0.9')
        self.formal = OLD
        with self.assertRaises(ValueError):
            self.publish('v1.0.9')
        self.assertFalse(self.new)

    def test_formal(self):
        self.stage('v1.0.9')
        self.publish('v1.0.9')
        self.assertFalse(self.new['draft'])
        self.assertFalse(self.new['prerelease'])
        self.assertIn('## Changes', self.new['body'])

    def test_apk_boundary(self):
        limit = 512 * 1024 * 1024
        for size in (limit, limit - 1):
            check_apk_size(size)
        for size in (0, limit + 1):
            with self.assertRaises(ValueError):
                check_apk_size(size)

    def test_non_apk_digest(self):
        self.files['windows.zip'] = dict(size=42, sha256='c' * 64)
        with self.assertRaises(ValueError):
            self.stage()
        self.assertFalse(self.old['draft'])

    def test_post_publish_formal_move(self):
        self.stage('v1.0.9')
        self.faults.add('moved at patch')
        with self.assertRaises(ValueError):
            self.publish('v1.0.9')
        self.assertTrue(self.new['draft'])

    def test_formal_asset_lost(self):
        self.stage('v1.0.9')
        self.faults.add('missing after patch')
        with self.assertRaises(ValueError):
            self.publish('v1.0.9')
        self.assertTrue(self.new['draft'])

    def test_formal_unknown_visibility(self):
        self.stage('v1.0.9')
        self.faults.add('unreadable')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish('v1.0.9')
        self.assertFalse(self.new['draft'])

    def test_restore_missing_tag_requires_confirmation(self):
        self.stage()
        self.faults.update(('publish', 'rollback'))
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.ref = None
        with self.assertRaisesRegex(ValueError, 'Missing preview tag'):
            publisher.recover_pending()
        self.assertIsNone(self.ref)
        publisher.recover_pending(allow_create=True)
        self.assertEqual(self.ref, OLD)
        self.assertFalse(self.old['draft'])

    def add_portable_assets(self):
        self.old['assets'] = [dict(name='fqapp-windows-portable-v1.0.9.zip' + ext,
                                  digest='sha256:' + 'a' * 64, state='uploaded', size=42)
                              for ext in ('', '.signed')]

    def windows_swap(self):
        self.add_portable_assets()
        self.stage()
        self.publish()

    def change_windows_build(self):
        name = 'fqapp-windows-v1.0.9.zip'
        self.old['assets'].append(dict(name=name, size=42, state='uploaded',
                                       digest='sha256:' + 'b' * 64))
        self.files[name] = dict(size=42, sha256=hashlib.sha256(bytes(42)).hexdigest())
        Path('out', name).write_bytes(bytes(42))

    def starter(self, suffix=''):
        self.change_windows_build()
        asset = dict(id=25, name='fqapp-windows-portable-v1.0.9.zip' + suffix,
                     size=0, state='starter', digest=None, uploader={'login': 'github-actions[bot]'})
        self.old['assets'].append(asset)
        return asset

    def test_empty_portable_upload_does_not_block_new_windows_build(self):
        self.starter()
        self.stage()
        self.assertEqual(self.removed_assets, [25])
        self.publish()
        publisher.finish()
        self.assertFalse(self.old)
        self.assertFalse(self.new['draft'])

    def test_failed_approval_upload_preserves_zip_on_rollback(self):
        self.starter('.signed')
        self.old['assets'].append(dict(id=26, name='fqapp-windows-portable-v1.0.9.zip',
                                       size=42, state='uploaded', digest='sha256:' + 'c' * 64))
        self.stage()
        self.faults.add('publish')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.removed_assets, [25])
        self.assertEqual(self.old['assets'][-1]['id'], 26)

    def test_never_delete_nonempty_unrelated_or_unidentified_assets(self):
        asset = self.starter()
        original = asset.copy()
        for change in (dict(state='uploaded'), dict(size=1), dict(id=None), dict(id=True),
                       dict(uploader=None), dict(uploader={'login': 'manual'}),
                       dict(digest='sha256:' + 'f' * 64),
                       dict(name='fqapp-windows-portable-v1.0.8.zip')):
            with self.subTest(change=change):
                asset.update(original)
                asset.update(change)
                self.stage()
                with self.assertRaisesRegex(ValueError, 'Cannot verify Windows portable assets'):
                    self.publish()
                self.assertFalse(self.old['draft'])
                self.assertEqual(self.removed_assets, [])

    def test_recheck_empty_upload_before_delete(self):
        asset = self.starter()
        snapshot = dict(self.old, assets=[a.copy() for a in self.old['assets']])
        for change in (dict(state='uploaded', size=42), dict(id=27)):
            with self.subTest(change=change):
                asset.update(snapshot['assets'][-1])
                asset.update(change)
                with patch.object(publisher, 'recover_pending', return_value=(snapshot, OLD)):
                    with self.assertRaises(ValueError):
                        publisher.prepare(NEW)
                self.assertEqual(self.removed_assets, [])
        asset.update(snapshot['assets'][-1])
        with patch.object(publisher, 'recover_pending', return_value=(dict(snapshot, id=99), OLD)):
            with self.assertRaises(ValueError):
                publisher.prepare(NEW)
        self.assertEqual(self.removed_assets, [])

    def test_empty_upload_cleanup_requires_unchanged_tag(self):
        self.starter()
        self.ref = NEW
        with patch.object(publisher, 'recover_pending', return_value=(self.old, OLD)):
            with self.assertRaisesRegex(ValueError, 'Preview changed'):
                publisher.prepare(NEW)
        self.assertFalse(self.removed_assets)

    def test_unconfirmed_empty_upload_cleanup_stops_before_staging(self):
        self.starter()
        self.faults.add('delete ignored')
        with self.assertRaises(ValueError):
            publisher.prepare(NEW)
        self.assertFalse(self.old['draft'])
        self.assertFalse(Path('preview-state.json').exists())

    def test_missing_portable_digest_stops_before_hiding_old_release(self):
        self.add_portable_assets()
        del self.old['assets'][0]['digest']
        self.stage()
        with self.assertRaisesRegex(ValueError, 'Cannot verify Windows portable assets'):
            self.publish()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)
        self.assertFalse(self.new)

    def test_rollback_rechecks_portable_zip_and_approval(self):
        self.add_portable_assets()
        self.change_windows_build()
        self.stage()
        self.faults.add('outage')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        for asset in self.old['assets'][:2]:
            with self.subTest(asset=asset['name']):
                original = asset['digest']
                asset['digest'] = 'sha256:' + 'c' * 64
                with self.assertRaisesRegex(ValueError, 'portable assets changed'):
                    publisher.recover_pending()
                self.assertTrue(self.old['draft'])
                self.assertTrue(self.new['draft'])
                asset['digest'] = original
        publisher.recover_pending()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)

    def test_changed_windows_build_needs_no_portable_transfer(self):
        self.add_portable_assets()
        self.change_windows_build()
        self.stage()
        self.publish()
        publisher.finish()
        self.assertFalse(self.old)
        self.assertEqual(publisher.portable_fingerprint(self.new), 'none')

    def test_rollback_does_not_republish_revoked_approval(self):
        self.add_portable_assets()
        self.stage()
        self.faults.add('outage')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.old['assets'].pop()
        with self.assertRaisesRegex(ValueError, 'portable assets changed'):
            publisher.recover_pending()
        self.assertTrue(self.old['draft'])
        self.assertEqual(len(self.old['assets']), 1)

    def test_windows_missing_on_recovery(self):
        self.windows_swap()
        publisher.recover_pending()
        self.assertTrue(self.old['tag_name'].startswith('fqapp-review-'))
        self.assertEqual(len(self.old['assets']), 2)

    def test_windows_feed_lost_after_claim(self):
        self.windows_swap()
        self.old['assets'].pop()
        self.new['assets'].extend(self.old['assets'])
        publisher.finish()
        self.assertTrue(self.old['tag_name'].startswith('fqapp-review-'))

    def test_windows_transfer_confirmed(self):
        self.windows_swap()
        self.new['assets'].extend(self.old['assets'])
        publisher.finish()
        self.assertFalse(self.old)

    def complete_approval_move(self):
        self.add_portable_assets()
        self.change_windows_build()
        normal = self.old['assets'][-1]
        normal['digest'] = 'sha256:' + self.files[normal['name']]['sha256']
        self.stage()
        self.publish()
        # Restore-Preview claims the old approval before uploading it to the replacement.
        self.new['assets'].append(self.old['assets'][0].copy())
        approval = self.old['assets'].pop(1)
        self.new['assets'].append(approval.copy())

    def test_finish_after_approval_move(self):
        self.complete_approval_move()
        publisher.finish()
        self.assertFalse(self.old)

    def test_recover_after_approval_move(self):
        self.complete_approval_move()
        publisher.recover_pending()
        self.assertFalse(self.old)

    def test_changed_destination_approval_keeps_backup(self):
        self.complete_approval_move()
        self.new['assets'][-1]['digest'] = 'sha256:' + 'c' * 64
        publisher.finish()
        self.assertTrue(self.old['tag_name'].startswith('fqapp-review-'))

    def test_changed_source_zip_keeps_backup_after_approval_move(self):
        self.complete_approval_move()
        self.old['assets'][0]['digest'] = 'sha256:' + 'd' * 64
        publisher.finish()
        self.assertTrue(self.old['tag_name'].startswith('fqapp-review-'))

    def test_existing_formal_release_stops_before_upload(self):
        self.faults.add('duplicate')
        with self.assertRaises(ValueError):
            self.stage('v1.0.9')
        self.assertFalse(self.new)

    def test_formal_tag_rechecked_before_each_attempt(self):
        self.stage('v1.0.9')
        self.faults.add('move before retry')
        with self.assertRaises(ValueError):
            self.publish('v1.0.9')
        self.assertFalse(getattr(self, 'published', False))

    def test_changed_draft_target_is_retained(self):
        self.stage()
        self.new['target_commitish'] = OLD
        with self.assertRaisesRegex(ValueError, 'Verified draft has changed'):
            self.publish()
        self.assertTrue(self.new['draft'])
        self.assertFalse(self.old['draft'])

    def test_draft_notes_changed_without_touching_marker(self):
        self.stage()
        self.new['body'] += 'changed'
        with self.assertRaises(ValueError):
            self.publish()
        self.assertFalse(self.old['draft'])

    def test_recovery_refuses_changed_backup(self):
        self.stage()
        self.faults.add('outage')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.old['assets'].clear()
        with self.assertRaises(ValueError):
            publisher.recover_pending()
        self.assertTrue(self.old['draft'])
        self.assertTrue(self.new['draft'])

    def test_recovery_never_deletes_modified_replacement(self):
        self.stage()
        self.faults.update(('publish', 'rollback'))
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.new['body'] = 'changed while private'
        publisher.recover_pending()
        self.assertFalse(self.old['draft'])
        self.assertEqual(self.ref, OLD)
        self.assertTrue(self.new['draft'])

    def test_unknown_journal_cannot_be_ignored(self):
        self.old.update(draft=True, tag_name='fqapp-rollback-corrupt')
        with self.assertRaises(ValueError):
            publisher.recover_pending()

    def test_recovery_preserves_unrelated_formal_draft(self):
        self.stage()
        self.faults.add('outage')
        with self.assertRaises(subprocess.CalledProcessError):
            self.publish()
        self.faults.clear()
        self.new.update(prerelease=False, tag_name='fqapp-draft-999-1')
        with self.assertRaises(ValueError):
            publisher.recover_pending()
        self.assertTrue(self.new['draft'])
        self.assertTrue(self.old['draft'])

    def test_finish_refuses_changed_backup(self):
        self.stage()
        self.publish()
        self.old['body'] = 'changed'
        with self.assertRaises(ValueError):
            publisher.finish()
        self.assertTrue(self.old['draft'])
