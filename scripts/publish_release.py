"""Stage all packages privately, verify by release ID, then publish.

Run from the release.yml checkout after assembling out/. A failed upload or
verification leaves the public release untouched. Only the final preview swap
requires a short gap; retry publication by ID without re-uploading packages.

Recovery runbook (Release workflow, master, blank tag): choose recover_only
without waiting for builds. fqapp-rollback-<new ID>-<old SHA>-<new SHA>-
<old fingerprint>.<new fingerprint>.<old portable fingerprint or none> identifies the old
release by its own ID. Inspect both release IDs and the preview ref on errors.
Only enable restore_missing_tag after confirming the tag was lost accidentally;
it creates an absent ref, never replaces an unexpected one. A lone tag without
an unambiguous journal requires maintainer reconciliation. If the portable ZIP
or approval changed while hidden, leave both drafts private and review the
change manually. Never restore a revoked approval to make recovery pass.

Before staging a new preview, prepare removes only confirmed empty starter
entries uploaded by GitHub Actions for the preview's optional ZIP or approval.
If verification fails, inspect the reported release/asset before retrying.

fqapp-review-* is retained for interrupted Windows transfers: check both ZIP
and approval on the public release, use the protected pack/review workflow if
needed, never reissue a withdrawn feed. Delete the retained private draft only
after review. Unclaimed fqapp-draft-* entries are advisory: check the matching
run/attempt and all journals before removing them. For a formal publishing
error check the logged release ID, tag commit and inventory before retrying;
if immutable, stop and issue a corrected release under a new tag.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import quote
from urllib.request import Request, urlopen

if __package__:
    from .android_update_metadata import generate
else:
    from android_update_metadata import generate


def api(path, method='GET', data=None, *, optional=False):
    repo = os.environ['GITHUB_REPOSITORY']
    args = ['gh', 'api', '--method', method, f'repos/{repo}/{path}']
    if data is not None:
        args += ['--input', '-']
    result = subprocess.run(args, input=json.dumps(data) if data is not None else None,
                            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=45)
    if result.returncode:
        if optional and re.search(r'\(HTTP 404\)', result.stderr):
            return None
        print(result.stderr, file=sys.stderr)
        result.check_returncode()
    result = json.loads(result.stdout or 'null')
    if method == 'GET' and not isinstance(result, (dict, list)):
        raise ValueError(f'Invalid response for {path}')
    return result


def retry(action):
    for delay in (1, 3, 6, None):
        try:
            return action()
        except (subprocess.SubprocessError, ValueError):
            if delay is None:
                raise
            time.sleep(delay)


class PublicationMismatch(ValueError):
    """Confirmed mismatch, distinct from a failed or undecodable API read."""


def verify(release, tag, expected, marker, draft):
    body = release.get('body') or ''
    if (release['draft'] != draft or release['tag_name'] != tag
            or (not draft and release['prerelease'] != (tag == 'preview'))
            or body.count('<!-- fqapp-android-') != 1 or marker not in body):
        raise PublicationMismatch('Unexpected release state or Android metadata')
    assets = release['assets']
    actual = {a['name']: {'size': a['size'], 'sha256': a.get('digest', '').removeprefix('sha256:')}
              for a in assets if a['state'] == 'uploaded' and
              re.fullmatch('sha256:[a-f0-9]{64}', a.get('digest') or '')}
    if len(assets) != len(expected) or actual != expected:
        raise PublicationMismatch(f'Release inventory mismatch: {actual}')
    meta = json.loads(marker.removeprefix('<!-- fqapp-android-v2 ').removesuffix(' -->'))
    for abi in ('arm64-v8a', 'armeabi-v7a'):
        name = f'app-{abi}-release.apk'
        asset = next(a for a in assets if a['name'] == name)
        if asset.get('digest') != 'sha256:' + meta['assets'][abi]['sha256']:
            raise PublicationMismatch(f'APK digest mismatch for {name}')


def upload(endpoint, name):
    # Address the draft by ID: no public staging tag or draft lookup required.
    repo = os.environ['GITHUB_REPOSITORY']
    url = f'https://uploads.github.com/repos/{repo}/{endpoint}/assets?name={quote(name)}'
    path = Path('out') / name
    with path.open('rb') as stream:
        req = Request(url, data=stream, headers={
            'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
            'Content-Type': 'application/octet-stream', 'Content-Length': str(path.stat().st_size)})
        with urlopen(req, timeout=180) as response:
            if response.status != 201:
                raise ValueError(f'Upload failed: {name}')
            return json.load(response)


def require_unpublished_tag(tag, sha):
    if api(f'commits/refs/tags/{tag}')['sha'] != sha:
        raise ValueError('Formal tag moved during staging')
    if api(f'releases/tags/{tag}', optional=True) is not None:
        raise ValueError(f'Release already exists for {tag}')


def normalized_notes(body):
    return (body or '').replace('\r\n', '\n').rstrip('\n')


def stage(tag, sha, expected, marker):
    # Reconstruct the canonical marker from the actual binaries, verified ABI
    # codes and APK-producing commit, independently of the assembled notes.
    if marker != generate(os.environ['BASE_VERSION'], tag, os.environ['ANDROID_SHA'],
                          os.environ['ANDROID_RUN']):
        raise ValueError('V2 metadata differs from the verified Android build')
    preview = tag == 'preview'
    if preview:
        notes = Path('notes.md').read_text(encoding='utf-8')
    else:
        require_unpublished_tag(tag, sha)
        generated = retry(lambda: api('releases/generate-notes', 'POST',
                                      {'tag_name': tag, 'target_commitish': sha}))
        notes = Path('out/VALIDATION.md').read_text(encoding='utf-8') + '\n' + generated['body']
    if notes.count('<!-- fqapp-android-') != 1 or marker not in notes:
        raise ValueError('Missing or ambiguous V2 marker in release notes')
    # An unpublished draft with a unique name avoids shadowing the public tag
    # during upload. No temporary Git tag is pushed.
    staging = f"fqapp-draft-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
    draft = api('releases', 'POST', {'tag_name': staging, 'target_commitish': sha,
                'name': os.environ['RELEASE_TITLE'], 'body': notes,
                'draft': True, 'prerelease': preview})
    if type(draft.get('id')) is not int or draft['id'] <= 0:
        raise ValueError('Invalid release ID')
    endpoint = f"releases/{draft['id']}"
    print(f'Staging {endpoint} for {tag}@{sha}', flush=True)
    if not draft['draft'] or draft['tag_name'] != staging:
        raise ValueError('Expected a private staging draft')

    # A name alone does not prove ownership. Compare the entire inventory
    # with this run's upload receipts, including on partial upload failure.
    receipts = {}

    def identity(asset):
        return (asset.get('id'), asset.get('size'), asset.get('state'), asset.get('digest'))

    def owns_draft(item):
        return (item['id'] == draft['id'] and item['prerelease'] == preview
                and item['target_commitish'] == sha and item['name'] == os.environ['RELEASE_TITLE']
                and normalized_notes(item['body']) == normalized_notes(notes)
                and len(item['assets']) == len(receipts)
                and {a['name']: identity(a) for a in item['assets']} == receipts)

    def verify_stage():
        item = api(endpoint)
        verify(item, staging, expected, marker, True)
        if not owns_draft(item):
            raise ValueError('Draft identity or release notes changed')
        return fingerprint(item)

    try:
        for name in expected:
            asset = upload(endpoint, name)
            if (not isinstance(asset, dict) or asset.get('name') != name
                    or type(asset.get('id')) is not int or asset['id'] <= 0
                    or asset.get('state') != 'uploaded' or asset.get('size') != expected[name]['size']
                    or not re.fullmatch('sha256:[a-f0-9]{64}', asset.get('digest') or '')):
                raise ValueError(f'Invalid upload receipt: {name}')
            receipts[name] = identity(asset)
        digest = retry(verify_stage)
    except Exception:
        discard(endpoint, staging, owns_draft)
        raise
    Path('verified-digest.txt').write_text(digest, encoding='ascii')
    Path('verified-draft.txt').write_text(endpoint, encoding='ascii')


REF = 'refs/tags/preview'
# Three full SHA-256 values fit in a single Git ref component using base64url.
HASH = r'[A-Za-z0-9_-]{43}'
BACKUP = re.compile(r'fqapp-rollback-([1-9]\d*)-([a-f0-9]{40})-([a-f0-9]{40})-'
                    rf'({HASH})\.({HASH})\.(none|{HASH})')
PORTABLE = re.compile(r'fqapp-windows-portable-v\d+\.\d+\.\d+\.zip(?:\.signed)?')


def checksum(value):
    payload = json.dumps(value, separators=(',', ':')).encode()
    return base64.urlsafe_b64encode(hashlib.sha256(payload).digest()).decode().rstrip('=')


def portable_fingerprint(release):
    assets = sorted((a['name'], a['size'], a['state'], a.get('digest'))
                    for a in release['assets'] if PORTABLE.fullmatch(a['name']))
    return checksum(assets) if assets else 'none'


def rollback_inventory_matches(release, prior, portable):
    # Two different same-sized uploads without a digest are indistinguishable.
    # Neither a missing hash nor a partial upload is safe to make public.
    return (fingerprint(release) == prior and portable_fingerprint(release) == portable
            and all(a['state'] == 'uploaded' and re.fullmatch('sha256:[a-f0-9]{64}', a.get('digest') or '')
                    for a in release['assets'] if PORTABLE.fullmatch(a['name'])))


def normal_windows(release):
    matches = [a for a in release['assets']
               if re.fullmatch(r'fqapp-windows-v[0-9]+\.[0-9]+\.[0-9]+\.zip', a['name'])]
    if len(matches) != 1:
        return None
    asset = matches[0]
    if asset.get('state') == 'uploaded' and re.fullmatch('sha256:[a-f0-9]{64}', asset.get('digest') or ''):
        return asset['name'], asset['digest']
    return None


def transfer_complete(previous, public, portable):
    prior, current = normal_windows(previous), normal_windows(public)
    if portable_fingerprint(previous) == portable:
        # A changed normal build needs fresh approval, not reuse.
        return (portable == 'none' or (prior and current and prior != current)
                or portable_fingerprint(public) == portable)

    # Restore-Preview removes the old .signed file before uploading it.
    # Only after publication, accept exactly that difference if the full
    # original inventory is on the new page and the old ZIP is unchanged.
    if not prior or prior != current or portable_fingerprint(public) != portable:
        return False
    name = prior[0].replace('windows-', 'windows-portable-')
    old_names = [a['name'] for a in previous['assets'] if PORTABLE.fullmatch(a['name'])]
    approvals = [a for a in public['assets'] if a['name'] == name + '.signed']
    return (old_names == [name] and len(approvals) == 1
            and portable_fingerprint({'assets': previous['assets'] + approvals}) == portable)


def cleanup(old, previous, public, portable):
    if not transfer_complete(previous, public, portable):
        # Do not block later previews or automatically restore a revoked feed.
        review = previous['tag_name'].replace('fqapp-rollback-', 'fqapp-review-', 1)
        print(f'::warning::Windows transfer incomplete. Keep {old} ({review}) for protected review.')
        api(old, 'PATCH', {'draft': True, 'tag_name': review})
        return
    api(old, 'DELETE')


def fingerprint(release):
    # Extra approved Windows assets can appear after publication. All required
    # assets and the release body must still match the verified staging draft.
    assets = sorted((a['name'], a['size'], a['state'], a.get('digest'))
                    for a in release['assets'] if not PORTABLE.fullmatch(a['name']))
    return checksum([release['id'], release['name'], normalized_notes(release['body']), assets])


def preview_ref():
    ref = retry(lambda: api('git/ref/tags/preview', optional=True))
    if ref is None:
        return None
    if (ref['object']['type'] != 'commit'
            or not re.fullmatch('[a-f0-9]{40}', ref['object']['sha'])):
        raise ValueError('Expected a lightweight preview tag')
    return ref['object']['sha']


def move(source, target):
    def push():
        current = preview_ref()
        if current == target:
            return
        if current != source:
            raise ValueError('Preview tag changed concurrently')
        subprocess.run(['git', 'push', f'--force-with-lease={REF}:{source}', 'origin',
                        f'{target}:{REF}'], timeout=60, check=True)
        if preview_ref() != target:
            raise ValueError('Preview tag change not confirmed')
    retry(push)


def public_preview():
    release = retry(lambda: api('releases/tags/preview', optional=True))
    if release is not None and (not isinstance(release['id'], int) or release['draft'] or not release['prerelease']
                                or release['tag_name'] != 'preview'):
        raise ValueError('Unexpected public preview state')
    return release


def ensure_ref(target, allow_create):
    current = preview_ref()
    if current is None:
        if not allow_create:
            raise ValueError('Missing preview tag: inspect journal and run recover_only with restore_missing_tag')
        api('git/refs', 'POST', {'ref': REF, 'sha': target})
        if preview_ref() != target:
            raise ValueError('Missing preview tag could not be restored')


def recover(old, new_id, before, after, prior, digest, portable, *, allow_create=False):
    # The hidden release's own ID plus its tag encode the complete journal.
    # On outage rerun the preview workflow; keep both drafts until reconciled.
    # Never reissue a Windows approval: an interrupted transfer needs review.
    print(f'Recovering {old}@{before}, replacement releases/{new_id}@{after}', flush=True)
    item = retry(lambda: api(old))
    journal = f'fqapp-rollback-{new_id}-{before}-{after}-{prior}.{digest}.{portable}'
    if (not item['draft'] or not item['prerelease'] or item['tag_name'] != journal
            or f"releases/{item['id']}" != old or fingerprint(item) != prior):
        raise ValueError('Rollback journal changed; refusing recovery')
    public = public_preview()
    if public:
        if str(public['id']) != new_id or fingerprint(public) != digest:
            raise ValueError('Unexpected public preview during recovery; inspect both IDs')
        ensure_ref(after, allow_create)
        if preview_ref() != after:
            raise ValueError('Unexpected preview tag during recovery')
        cleanup(old, item, public, portable)
        return
    new = retry(lambda: api(f'releases/{new_id}'))
    if (str(new['id']) != new_id or not new['draft'] or not new['prerelease']
            or new['target_commitish'] != after or not re.fullmatch(r'fqapp-draft-\d+-\d+', new['tag_name'])):
        raise ValueError('Replacement visibility uncertain; rerun preview after API recovery')
    if not rollback_inventory_matches(item, prior, portable):
        raise ValueError('Rollback portable assets changed; inspect both drafts manually')
    ensure_ref(before, allow_create)
    move(after, before)

    def restore_once():
        # A PATCH may succeed even when its response is lost.
        current = api(old)
        if not rollback_inventory_matches(current, prior, portable) or preview_ref() != before:
            raise ValueError('Rollback target changed')
        if current['draft']:
            if current['tag_name'] != journal or public_preview() is not None:
                raise ValueError('Preview changed during recovery')
            api(old, 'PATCH', {'draft': False, 'tag_name': 'preview',
                               'target_commitish': before, 'prerelease': True})
        restored = public_preview()
        if not restored or not rollback_inventory_matches(restored, prior, portable) or preview_ref() != before:
            raise ValueError('Could not restore previous preview')

    retry(restore_once)
    discard_verified(f'releases/{new_id}', new['tag_name'], digest, after, True)


def discard_verified(endpoint, staging, digest, sha, preview):
    def unchanged(item):
        return (item['target_commitish'] == sha and item['prerelease'] == preview
                and fingerprint(item) == digest and portable_fingerprint(item) == 'none')

    discard(endpoint, staging, unchanged)


def discard(endpoint, staging, unchanged):
    try:
        item = api(endpoint)
        if not unchanged(item):
            print(f'::warning::Retaining changed draft {endpoint} for manual review')
            return
        if (item['draft'] and item['tag_name'] == staging
                and re.fullmatch(r'fqapp-draft-\d+-\d+', staging)):
            api(endpoint, 'DELETE')
    except (subprocess.SubprocessError, ValueError):
        print(f'::warning::Inspect unpublished {endpoint} ({staging}) before cleanup')


def recover_pending(*, allow_create=False):
    # Called under release-assets-preview before staging or Windows save.
    page = 1
    backups = []
    staged = []
    preview_drafts = []
    while True:
        releases = retry(lambda: api(f'releases?per_page=100&page={page}'))
        for item in releases:
            tag = item.get('tag_name') or ''
            match = BACKUP.fullmatch(tag)
            if item['draft'] and tag.startswith('fqapp-rollback-') and not match:
                raise ValueError(f"Unrecognized recovery journal on releases/{item['id']}; inspect manually")
            if item['draft'] and match:
                backups.append((f"releases/{item['id']}", *match.groups()))
            elif item['draft'] and tag == 'preview':
                preview_drafts.append(f"releases/{item['id']}")
            elif (item['draft'] and item['prerelease']
                  and re.fullmatch(r'fqapp-draft-\d+-\d+', tag)):
                staged.append(item)
        if len(releases) < 100:
            break
        page += 1
    if len(backups) > 1:
        raise ValueError(f'Ambiguous interrupted preview swaps: {backups}')
    # A withdrawn first publication has no previous release to journal.
    # Never report recovery success or delete an unclaimed draft in this state.
    if preview_drafts:
        raise ValueError(f'Inspect private preview drafts and tag manually: {preview_drafts}')
    for backup in backups:
        recover(*backup, allow_create=allow_create)
    # A naming convention is not proof of ownership. Only discard drafts
    # referenced by this run or the exact journal we just rolled back.
    for item in staged:
        if not any(str(item['id']) == backup[1] for backup in backups):
            print(f"::warning::Inspect unclaimed staging draft releases/{item['id']} before manual cleanup")
    previous = public_preview()
    before = preview_ref()
    if bool(previous) != bool(before):
        raise ValueError('Preview tag and release disagree; inspect manually')
    return previous, before


def prune_failed_uploads(previous, before):
    # Both Windows uploaders and this step hold release-assets-preview.
    # A GitHub 502 can leave a zero-byte "starter" under the reserved name.
    # Never relax rollback validation or delete by name alone.
    normal = normal_windows(previous)
    if not normal:
        return previous
    name = normal[0].replace('windows-', 'windows-portable-')

    def empty_starter(asset):
        uploader = asset.get('uploader')
        return (asset['name'] in (name, name + '.signed') and asset['state'] == 'starter'
                and isinstance(uploader, dict) and uploader.get('login') == 'github-actions[bot]'
                and type(asset.get('size')) is int and asset['size'] == 0
                and asset.get('digest') in (None, '')
                and type(asset.get('id')) is int and asset['id'] > 0)

    release_id = previous['id']
    for asset in previous['assets']:
        if not empty_starter(asset):
            continue
        asset_id = asset['id']
        label = f"releases/{release_id} asset {asset_id} ({asset['name']})"
        current = public_preview()
        if (not current or current['id'] != release_id or preview_ref() != before
                or fingerprint(current) != fingerprint(previous)
                or portable_fingerprint(current) != portable_fingerprint(previous)):
            raise ValueError(f'Preview changed before cleanup of {label}')
        matches = [a for a in current['assets'] if a.get('id') == asset_id or a['name'] == asset['name']]
        if (len(matches) != 1 or not empty_starter(matches[0])
                or matches[0]['id'] != asset_id or matches[0]['name'] != asset['name']):
            raise ValueError(f'Cannot confirm failed upload for {label}')
        expected = [a for a in current['assets'] if a.get('id') != asset_id]
        print(f'Removing failed empty upload from {label}')
        api(f'releases/assets/{asset_id}', 'DELETE')
        previous = public_preview()
        if (not previous or previous['id'] != release_id or preview_ref() != before
                or fingerprint(previous) != fingerprint(current)
                or portable_fingerprint(previous) != portable_fingerprint({'assets': expected})):
            raise ValueError(f'Cannot confirm cleanup of {label}')
    return previous


def prepare(sha):
    previous, before = recover_pending()
    if previous:
        if before != sha:
            comparison = retry(lambda: api(f'compare/{before}...{sha}?per_page=1'))
            if comparison['status'] == 'behind' and os.environ.get('GITHUB_EVENT_NAME') == 'push':
                print(f'Skipping superseded preview {sha}; already published {before}')
                return
            if comparison['status'] != 'ahead':
                raise ValueError('Refusing stale or divergent preview')
        elif os.environ.get('GITHUB_EVENT_NAME') == 'push':
            print('Preview already published')
            return
        previous = prune_failed_uploads(previous, before)
    Path('preview-state.json').write_text(json.dumps({
        'previous': previous and previous['id'], 'before': before, 'after': sha,
        'prior': previous and fingerprint(previous)}))
    if previous:
        Path('previous-id.txt').write_text(str(previous['id']))


def publish(tag, sha, expected, marker):
    endpoint = Path('verified-draft.txt').read_text(encoding='ascii')
    preview = tag == 'preview'
    staging = f"fqapp-draft-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
    new_id = endpoint.split('/')[-1]
    old = None
    digest = Path('verified-digest.txt').read_text(encoding='ascii')

    def verify_draft(draft):
        verify(draft, staging, expected, marker, True)
        if (fingerprint(draft) != digest or draft['prerelease'] != preview
                or draft['target_commitish'] != sha or str(draft['id']) != new_id):
            raise ValueError('Verified draft has changed')

    try:
        draft = retry(lambda: api(endpoint))
        verify_draft(draft)
        if preview:
            state = json.loads(Path('preview-state.json').read_text())
            current = public_preview()
            before, prior = state['before'], state['prior']
            if ((current and current['id']) != state['previous'] or state['after'] != sha
                    or (current and fingerprint(current) != prior) or preview_ref() != before):
                raise ValueError('Preview changed during staging')
            if current:
                old = f"releases/{current['id']}"
                portable = portable_fingerprint(current)
                if not rollback_inventory_matches(current, prior, portable):
                    ids = [a.get('id') for a in current['assets'] if PORTABLE.fullmatch(a['name'])]
                    raise ValueError(f'Cannot verify Windows portable assets for rollback; '
                                     f'inspect {old} asset IDs {ids} before retrying')
    except Exception:
        discard_verified(endpoint, staging, digest, sha, preview)
        raise

    def verify_public(actual):
        verify(actual, tag, expected, marker, False)
        if fingerprint(actual) != digest or str(actual['id']) != new_id:
            raise PublicationMismatch('Unexpected public release identity or content')
        if preview:
            if preview_ref() != sha:
                raise PublicationMismatch('Published preview tag mismatch')
        else:
            commit = api(f'commits/refs/tags/{tag}')['sha']
            if not re.fullmatch('[a-f0-9]{40}', commit):
                raise ValueError('Malformed formal tag response')
            if commit != sha:
                raise PublicationMismatch('Published formal tag mismatch')

    def publish_once():
        current = api(endpoint)
        if current['draft']:
            verify_draft(current)
            if preview:
                if preview_ref() != (sha if old else None) or public_preview() is not None:
                    raise ValueError('Preview changed before publication')
            else:
                require_unpublished_tag(tag, sha)
            api(endpoint, 'PATCH', {'tag_name': tag, 'target_commitish': sha,
                                    'draft': False, 'prerelease': preview})
        verify_public(api(endpoint))

    try:
        if old:
            backup = f'fqapp-rollback-{new_id}-{before}-{sha}-{prior}.{digest}.{portable}'
            print(f'Swap {old} -> {endpoint}; recovery tag: {backup}', flush=True)
            hidden = api(old, 'PATCH', {'draft': True, 'tag_name': backup})
            if (not hidden['draft'] or hidden['tag_name'] != backup
                    or not rollback_inventory_matches(hidden, prior, portable)):
                raise ValueError('Could not journal previous release')
            move(before, sha)
        # First publication lets GitHub create the tag with the release.
        retry(publish_once)
    except Exception:
        if old:
            print(f'::warning::Check {old} and {endpoint}; rerun preview to resume {backup}')
            previous = retry(lambda: api(old))
            if previous['draft'] and previous['tag_name'] == backup:
                actual = retry(lambda: api(endpoint))
                if not actual['draft'] and actual['tag_name'] == tag:
                    try:
                        verify_public(actual)
                    except PublicationMismatch:
                        api(endpoint, 'PATCH', {'draft': True, 'tag_name': staging})
                    else:
                        return
                recover(old, new_id, before, sha, prior, digest, portable)
        else:
            print(f'::warning::Inspect {endpoint} ({tag}@{sha}) before retrying publication')
            actual = retry(lambda: api(endpoint))
            if actual['draft']:
                discard_verified(endpoint, staging, digest, sha, preview)
            elif actual['tag_name'] == tag and str(actual['id']) == new_id:
                # Only retract our own confirmed invalid publication. Transport
                # errors or malformed JSON leave visibility unchanged for review.
                try:
                    verify_public(actual)
                except PublicationMismatch:
                    print(f'::error::Invalid publication {endpoint}; withdrawing, verify manually if immutable')
                    hidden = api(endpoint, 'PATCH', {'draft': True})
                    if not hidden['draft']:
                        raise ValueError(f'Cannot withdraw {endpoint}; manual action required')
                else:
                    return
        raise


def finish():
    state = json.loads(Path('preview-state.json').read_text())
    if state['previous']:
        old = f"releases/{state['previous']}"
        item = retry(lambda: api(old))
        new_id = Path('verified-draft.txt').read_text().split('/')[-1]
        current = public_preview()
        if not current or str(current['id']) != new_id or preview_ref() != state['after']:
            raise ValueError('Replacement changed before cleanup')
        journal = BACKUP.fullmatch(item['tag_name'])
        if (not item['draft'] or not journal or journal.groups()[:5] != (
                new_id, state['before'], state['after'], fingerprint(item), fingerprint(current))):
            raise ValueError('Unexpected rollback draft or assets; refusing deletion')
        cleanup(old, item, current, journal[6])


if __name__ == '__main__':
    if sys.argv[1] == 'recover-only':
        recover_pending(allow_create=os.environ.get('RESTORE_MISSING_TAG') == 'true')
    elif sys.argv[1] == 'prepare':
        prepare(os.environ['SHA'])
    elif sys.argv[1] == 'finish':
        finish()
    else:
        operation = {'stage': stage, 'publish': publish}[sys.argv[1]]
        operation(os.environ['RELEASE_TAG'], os.environ['SHA'],
                  json.loads(Path('expected-release-assets.json').read_text(encoding='utf-8')),
                  Path('android-update.txt').read_text(encoding='utf-8').strip())
