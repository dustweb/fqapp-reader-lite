import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:fqapp/pages/book_cover_settings_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/services/theme_package_files.dart';
import 'support/app_ui_host.dart';

class _Picker extends ThemePackageFiles {
  final removed = <String>[];
  @override
  Future<String?> pickImageAsset() async => '/mock/draft.png';
  @override
  Future<void> discardDraftBackgrounds(
    Iterable<String?> paths, {
    required Iterable<ThemePackage> retainedPackages,
    bool Function(String)? canDelete,
  }) async {
    removed.addAll(paths.whereType<String>());
  }
}

class _FailOnce extends InMemorySharedPreferencesStore {
  _FailOnce() : super.withData({});
  bool failed = false;
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!failed && key.endsWith(BookCoverPreferences.key)) {
      failed = true;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  final store = BookCoverPreferences.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store.load(await SharedPreferences.getInstance());
  });
  test('missing and damaged local options keep legacy rendering', () {
    for (final raw in [null, false, '{', '[]']) {
      expect(BookCoverOptions.decode(raw).active, isFalse);
    }
    final v = BookCoverOptions.decode(
      '{"day":{"author":false,"ratio":"invalid","spec":{"shape":"invalid"}},"night":1,"custom":true}',
    );
    expect(v.custom, isTrue);
    expect(v.day.author, isFalse);
    expect(v.day.spec.shape, 'rounded');
    expect(v.day.ratio, CoverRatio.original);
    expect(v.night.title, isTrue);
  });
  test(
    'album limit and assignment survive a restart and independent night design',
    () async {
      await store.save(
        BookCoverOptions(
          custom: true,
          nightFollowsDay: false,
          day: CoverDesign(
            spec: ThemeCoverSpec(
              rotateAlbum: true,
              albumPaths: List.generate(16, (i) => '/mock/$i.png'),
            ),
          ),
          night: const CoverDesign(author: false, ratio: CoverRatio.square),
        ),
      );
      final reloaded = BookCoverPreferences()
        ..load(await SharedPreferences.getInstance());
      addTearDown(reloaded.dispose);
      expect(reloaded.value.day.spec.albumPaths, hasLength(12));
      expect(
        reloaded.value.day.spec.resolveCoverPath('book:1'),
        store.value.day.spec.resolveCoverPath('book:1'),
      );
      expect(reloaded.value.design(Brightness.dark).author, isFalse);
      expect(
        reloaded.value
            .copyWith(nightFollowsDay: true)
            .design(Brightness.dark)
            .author,
        isTrue,
      );
    },
  );
  Future<void> tap(WidgetTester t, String label) async {
    final target = find.text(label);
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester t, {
    _Picker? picker,
    Size size = const Size(390, 844),
  }) async {
    await t.binding.setSurfaceSize(size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    final ui = AppThemeStyleStore(missingStyle: AppThemeStyle.classic);
    addTearDown(ui.dispose);
    await t.pumpWidget(
      AppUiHost(
        store: ui,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => BookCoverSettingsPage(files: picker),
                ),
              ),
              child: const Text('打开封面'),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await tap(t, '打开封面');
  }

  testWidgets('night edits stay in the draft until applied, then persist', (
    t,
  ) async {
    await open(t);
    for (final label in ['自定义封面', '夜间', '夜间沿用日间', '显示作者', '优先使用默认封面']) {
      await tap(t, label);
    }
    expect(store.value.active, isFalse);
    await tap(t, '应用');
    expect(find.byType(BookCoverSettingsPage), findsNothing);
    store.load(await SharedPreferences.getInstance());
    expect(store.value.day.author, isTrue);
    expect(store.value.design(Brightness.dark).author, isFalse);
    expect(store.value.preferTemplate, isTrue);
  });
  testWidgets('cancel cleans up only newly picked files', (t) async {
    final picker = _Picker();
    await store.save(
      const BookCoverOptions(
        custom: true,
        day: CoverDesign(
          spec: ThemeCoverSpec(defaultCoverPath: '/mock/old.png'),
        ),
      ),
    );
    await open(t, picker: picker);
    await tap(t, '默认图片');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(picker.removed, ['/mock/draft.png']);
    expect(store.value.day.spec.defaultCoverPath, '/mock/old.png');
  });
  testWidgets('day reset preserves the file also referenced at night', (
    t,
  ) async {
    final picker = _Picker();
    const shared = '/mock/shared.png';
    await store.save(
      const BookCoverOptions(
        custom: true,
        day: CoverDesign(
          spec: ThemeCoverSpec(
            defaultCoverPath: shared,
            albumPaths: ['/mock/unused.png'],
          ),
        ),
        night: CoverDesign(spec: ThemeCoverSpec(defaultCoverPath: shared)),
      ),
    );
    await open(t, picker: picker);
    await tap(t, '恢复默认');
    await tap(t, '应用');
    expect(picker.removed, ['/mock/unused.png']);
    expect(store.value.night.spec.defaultCoverPath, shared);
    expect(store.value.day.spec.defaultCoverPath, isNull);
  });
  testWidgets('failed save keeps the draft available for retry', (t) async {
    SharedPreferencesStorePlatform.instance = _FailOnce();
    await open(t);
    await tap(t, '自定义封面');
    await tap(t, '应用');
    expect(find.textContaining('未保存'), findsOneWidget);
    expect(store.value.active, isFalse);
    expect(
      (await SharedPreferences.getInstance()).get(BookCoverPreferences.key),
      isNull,
    );
    await tap(t, '应用');
    expect(store.value.custom, isTrue);
  });
  testWidgets('narrow screen and large fonts support both sets of controls', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await open(t, size: const Size(320, 640));
    for (final label in ['自定义封面', '夜间', '夜间沿用日间', '显示书名', '应用']) {
      await tap(t, label);
    }
    expect(t.takeException(), isNull);
    expect(store.value.night.title, isFalse);
  });
}
