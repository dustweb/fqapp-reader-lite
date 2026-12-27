import 'dart:async';
import 'dart:ffi' show Abi;

import 'package:http/http.dart' as http;

import 'android_update_api.dart';
import 'android_update_platform.dart';
import 'android_update_release.dart';
import 'app_build_info.dart';
import 'app_update_models.dart';

export 'android_update_release.dart' show AndroidApk;

class AndroidUpdateResult {
  const AndroidUpdateResult(
    this.status, {
    this.target = '',
    this.releaseVersion,
    this.revision,
    this.notes = '',
    this.apk,
    this.retryAt,
    this.freshnessUnknown = false,
  });
  final UpdateStatus status;
  final String target;
  final String? releaseVersion;
  final String? revision;

  // Never build a URL from display text or a remote link. Preview is a
  // rolling tag, while an official release tag is fixed by its V2 manifest.
  String releasePage(bool preview) {
    final version = apk?.version ?? releaseVersion;
    if (!preview &&
        version != null &&
        androidVersionPattern.hasMatch(version)) {
      return '$androidReleases/tag/v$version';
    }
    return AndroidUpdateCheck.releasePage(preview);
  }

  final String notes;
  final AndroidApk? apk;
  final DateTime? retryAt;
  final bool freshnessUnknown;
}

/// One operation per dialog. Closing the dialog aborts both the transport and
/// the fallback sequence, even if the first request is still waiting for DNS.
class AndroidUpdateCheck {
  AndroidUpdateCheck({
    this.channel = AppBuildInfo.channel,
    this.repository = AppBuildInfo.repository,
    this.revision = AppBuildInfo.revision,
    this.installation,
    Abi? abi,
    http.Client Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _abi = abi ?? Abi.current();

  final String channel;
  final String repository;
  final String revision;
  final AndroidInstallation? installation;
  final Abi _abi;
  final http.Client Function() _clientFactory;
  http.Client? _client;
  Future<AndroidUpdateResult>? _pending;
  bool? _pendingPreview;
  bool _direct = false;
  Completer<void>? _stop;

  static String releasePage(bool preview) =>
      '$androidReleases/${preview ? 'tag/preview' : 'latest'}';

  void cancel() {
    _stop?.complete();
    _stop = null;
    _client?.close();
    _client = null;
    _pending = null;
  }

  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) {
    if (_pending != null && preview == _pendingPreview && direct == _direct) {
      return _pending!;
    }
    cancel();
    _direct = direct;
    _pendingPreview = preview;
    final client = _client = _clientFactory();
    final stop = _stop = Completer<void>();
    return _pending = _run(preview, client, stop).whenComplete(() {
      if (_stop == stop) cancel();
    });
  }

  Future<AndroidUpdateResult> _run(
    bool preview,
    http.Client client,
    Completer<void> stop,
  ) async {
    const failed = AndroidUpdateResult(UpdateStatus.unavailable);
    var target = '';
    try {
      return await Future.any([
        _check(
          preview,
          AndroidUpdateApi(client, stop, _direct),
          (value) => target = value,
        ),
        stop.future.then((_) => failed),
      ]).timeout(
        const Duration(seconds: 15),
        onTimeout: () => target.isEmpty
            ? failed
            : AndroidUpdateResult(
                UpdateStatus.unverified,
                target: target,
                freshnessUnknown: true,
              ),
      );
    } on AndroidRateLimited catch (error) {
      return AndroidUpdateResult(
        UpdateStatus.rateLimited,
        target: target,
        retryAt: error.retryAt,
      );
    } on FormatException {
      return const AndroidUpdateResult(UpdateStatus.unverified);
    } on Exception {
      return target.isEmpty
          ? failed
          : AndroidUpdateResult(UpdateStatus.unverified, target: target);
    }
  }

  Future<AndroidUpdateResult> _check(
    bool preview,
    AndroidUpdateApi api,
    void Function(String) onTarget,
  ) async {
    const unsupported = AndroidUpdateResult(UpdateStatus.unsupported);
    if (repository != androidRepository ||
        !{'preview', 'release'}.contains(channel) ||
        !androidShaPattern.hasMatch(revision)) {
      return unsupported;
    }
    final arch = switch (_abi) {
      Abi.androidArm64 => 'arm64-v8a',
      Abi.androidArm => 'armeabi-v7a',
      _ => null,
    };
    if (arch == null) return unsupported;
    final local = installation ?? await AndroidUpdatePlatform.identity();
    if (!local.official ||
        local.code < 1 ||
        !androidVersionPattern.hasMatch(local.version)) {
      return unsupported;
    }
    final first = await api.get(
      'releases/${preview ? 'tags/preview' : 'latest'}',
      (data) => AndroidRelease.parse(data, preview, arch),
      reserveCompare: preview || channel == 'preview',
      release: true,
    );
    final release = first.data;
    final target = '${release.version} · ${release.ref.substring(0, 7)}';
    onTarget(target);
    if (first.fromProxy) {
      return AndroidUpdateResult(
        UpdateStatus.unverified,
        target: target,
        freshnessUnknown: true,
      );
    }
    final order = _compare(release.version, local.version);
    UpdateStatus status;
    final code = release.apk.code;
    // Version ordering alone is sufficient only between stable releases.
    // Any transition involving a preview also requires proven ancestry.
    if (order < 0 || code < local.code) {
      status = UpdateStatus.behind;
    } else if (!preview && channel == 'release') {
      status = order > 0 || code > local.code
          ? UpdateStatus.available
          : UpdateStatus.current;
    } else if (release.ref == revision) {
      // A rebuild of the same commit is an update only with a higher ABI code.
      status = code > local.code
          ? UpdateStatus.available
          : UpdateStatus.current;
    } else if (release.ancestors.contains(revision)) {
      // Run IDs identify builds but do not prove Git ancestry.
      status = UpdateStatus.available;
    } else {
      try {
        status = (await api.get(
          'compare/$revision...${release.ref}?per_page=1&page=2',
          (data) => switch (data['status']) {
            'ahead' => UpdateStatus.available,
            'behind' => UpdateStatus.behind,
            'identical' => UpdateStatus.current,
            'diverged' => UpdateStatus.unverified,
            _ => throw const FormatException(),
          },
        )).data;
      } on AndroidRateLimited catch (error) {
        return AndroidUpdateResult(
          UpdateStatus.rateLimited,
          target: target,
          releaseVersion: release.version,
          retryAt: error.retryAt,
        );
      } on Exception {
        status = UpdateStatus.unverified;
      }
    }
    return AndroidUpdateResult(
      status,
      target: target,
      releaseVersion: release.version,
      revision: release.ref,
      notes: release.notes,
      apk: status == UpdateStatus.available ? release.apk : null,
    );
  }
}

int _compare(String remote, String local) {
  final left = remote.split('.');
  final right = local.split('.');
  for (var i = 0; i < 3; i++) {
    final order = int.parse(left[i]).compareTo(int.parse(right[i]));
    if (order != 0) return order;
  }
  return 0;
}

/// Per-surface cancellation with one in-flight transport per feed and policy.
/// A manual check can join an official-only lookup, never the reverse.
class AndroidUpdatePool {
  AndroidUpdatePool({AndroidUpdateCheck Function()? create})
    : _create = create ?? AndroidUpdateCheck.new;
  static final instance = AndroidUpdatePool();
  final AndroidUpdateCheck Function() _create;
  final _jobs = <(bool, bool), _CheckJob>{};

  AndroidUpdateCheck client() => _SharedCheck(this);

  _CheckJob _join(bool preview, bool direct) {
    final strict = _jobs[(preview, true)];
    if (strict != null) return strict;
    final key = (preview, direct);
    return _jobs.putIfAbsent(key, () {
      final check = _create();
      late final _CheckJob job;
      void remove() {
        if (identical(_jobs[key], job)) _jobs.remove(key);
      }

      job = _CheckJob(
        check.check(preview, direct: direct).whenComplete(remove),
        () {
          remove();
          check.cancel();
        },
      );
      return job;
    });
  }
}

class _CheckJob {
  _CheckJob(this.result, this.abort);
  final Future<AndroidUpdateResult> result;
  final void Function() abort;
  int users = 0;
}

class _SharedCheck extends AndroidUpdateCheck {
  _SharedCheck(this.pool);
  final AndroidUpdatePool pool;
  void Function()? _leave;
  (bool, bool)? _key;
  Future<AndroidUpdateResult>? _active;

  @override
  void cancel() => _leave?.call();

  @override
  Future<AndroidUpdateResult> check(bool preview, {bool direct = false}) {
    final key = (preview, direct);
    if (_active != null && _key == key) return _active!;
    cancel();
    final job = pool._join(preview, direct);
    job.users++;
    final done = Completer<AndroidUpdateResult>();
    _key = key;
    _active = done.future;
    void detach() {
      _leave = null;
      _active = null;
      job.users--;
    }

    _leave = () {
      detach();
      done.complete(const AndroidUpdateResult(UpdateStatus.unavailable));
      if (job.users == 0) job.abort();
    };
    job.result.then(
      (value) {
        if (done.isCompleted) return;
        detach();
        done.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (done.isCompleted) return;
        detach();
        done.completeError(error, stack);
      },
    );
    return done.future;
  }
}
