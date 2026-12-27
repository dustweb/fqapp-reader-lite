import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/book_cover_preferences.dart';
import 'package:fqapp/services/poster_cache.dart';
import 'package:fqapp/widgets/audio/audio_cover_card.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/audio/audio_floating_player.dart';

import 'support/app_ui_host.dart';

const _width = 162.0;
const _height = 50.0;
const _closeWidth = 74.0;
const _surface = Size(400, 800);

Finder get _pan => find.byWidgetPredicate(
  (widget) => widget is GestureDetector && widget.onPanStart != null,
);

AnimatedPositioned _positioned(WidgetTester tester) =>
    tester.widget<AnimatedPositioned>(find.byType(AnimatedPositioned));

Future<void> _pump(
  WidgetTester tester, {
  required List<int> closes,
  VoidCallback? onToggle,
  double bottomInset = 0,
  EdgeInsets viewPadding = EdgeInsets.zero,
  bool reduceMotion = false,
  String cover = '',
  bool highContrast = false,
  bool playing = false,
  bool visible = true,
  bool monochrome = false,
}) async {
  tester.view.physicalSize = _surface;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final position = ValueNotifier<Duration>(Duration.zero);
  addTearDown(position.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            viewPadding: viewPadding,
            disableAnimations: reduceMotion,
            highContrast: highContrast,
          ),
          child: Material(
            child: SizedBox.expand(
              child: AudioFloatingPlayer(
                title: 'test',
                cover: cover,
                progress: position,
                readProgress: () => 0,
                playing: playing,
                loading: false,
                canToggle: true,
                visible: visible,
                monochrome: monochrome,
                bottomInset: bottomInset,
                onOpen: () {},
                onToggle: onToggle ?? () {},
                onClose: () => closes[0]++,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

RRect _edge(WidgetTester tester) {
  final island = find.byKey(const ValueKey('audio-floating-island'));
  return tester
      .widget<ClipRRect>(island)
      .clipper!
      .getClip(tester.getSize(island));
}

Future<void> _pumpExpressive(
  WidgetTester tester, {
  required bool playing,
}) async {
  final store = AppThemeStyleStore()..value = AppThemeStyle.expressive;
  final progress = ValueNotifier<double>(.4);
  addTearDown(store.dispose);
  addTearDown(progress.dispose);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _surface;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppUiHost(
      store: store,
      home: Material(
        child: AudioFloatingPlayer(
          title: '听书标题和播放进度',
          cover: playing ? 'https://example.invalid/expressive.png' : '',
          progress: progress,
          readProgress: () => progress.value,
          playing: playing,
          loading: false,
          canToggle: true,
          visible: true,
          bottomInset: 0,
          onOpen: () {},
          onToggle: () {},
          onClose: () {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('rotating book cover fits entirely inside the disc', (
    tester,
  ) async {
    await _pump(tester, closes: [0], cover: 'https://example.invalid/book.png');
    final image = find.byType(CachedNetworkImage);
    final jacket = tester.widget<CachedNetworkImage>(image);
    expect(jacket.fit, BoxFit.contain);
    expect(jacket.httpHeaders, PosterCacheFileService.coverHeaders);
    final size = tester.getSize(image);
    final disc = tester.getSize(find.byType(ClipOval));
    expect(
      Offset(size.width, size.height).distance,
      closeTo(disc.width, 0.001),
    );
  });

  testWidgets(
    'a blocked book card retries when Wi-Fi returns without changing the file key',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late ValueChanged<bool> changeWifi;
      final prefs = BookCoverPreferences(
        observeWifi: (callback) {
          changeWifi = callback;
          return () {};
        },
      );
      addTearDown(prefs.dispose);
      await prefs.save(const BookCoverOptions(wifiOnly: true));
      const url = 'https://example.invalid/portrait.jpg';
      await tester.pumpWidget(
        MaterialApp(
          home: BookCoverScope(
            notifier: prefs,
            child: const Center(
              child: SizedBox(
                width: 48,
                height: 64,
                child: AudioCoverImage(url: url),
              ),
            ),
          ),
        ),
      );
      final image = find.byType(CachedNetworkImage);
      final offline = tester.element(image);
      expect(
        tester.widget<CachedNetworkImage>(image).httpHeaders,
        PosterCacheFileService.coverHeaders,
      );
      changeWifi(true);
      await tester.pump();
      expect(tester.element(image), isNot(same(offline)));
      final online = tester.widget<CachedNetworkImage>(image);
      expect(online.imageUrl, url);
      expect(online.fit, BoxFit.contain);
      expect(online.cacheKey, isNull);
    },
  );
  testWidgets(
    'large text keeps the expressive title and progress inside the bar',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pumpExpressive(tester, playing: false);
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byKey(const Key('audio-floating-open')));
      final text = tester.getRect(find.text('听书标题和播放进度'));
      final track = tester.getRect(find.byType(LinearProgressIndicator));
      expect(text.top, greaterThanOrEqualTo(bar.top));
      expect(track.top, greaterThan(text.bottom));
      expect(track.bottom, lessThanOrEqualTo(bar.bottom));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'expressive playback ticks only while its rotating cover is shown',
    (tester) async {
      await _pumpExpressive(tester, playing: true);
      Future<void> expectStaticCover([double width = 316]) async {
        await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 2),
        );
        expect(_positioned(tester).width, width);
        expect(tester.binding.hasScheduledFrame, isFalse);
      }

      await expectStaticCover();
      tester.view.physicalSize = const Size(320, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(_positioned(tester).width, _width);
      expect(tester.binding.hasScheduledFrame, isTrue);
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await expectStaticCover(_width);
      dispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isTrue);
      tester.view.physicalSize = _surface;
      await expectStaticCover();
    },
  );

  testWidgets('hidden controls accept neither taps nor accessibility actions', (
    tester,
  ) async {
    final closes = [0];
    var toggles = 0;
    await _pump(tester, closes: closes, onToggle: () => toggles++);
    final toggle = find.byKey(const ValueKey('audio-floating-toggle'));
    final close = find.byKey(const ValueKey('audio-floating-close'));
    final island = find.byKey(const ValueKey('audio-floating-island'));

    Future<void> tapHidden(Finder button, String label) async {
      final center = tester.getCenter(button);
      expect(
        _edge(tester).contains(center - tester.getTopLeft(island)),
        isTrue,
      );
      expect(button.hitTestable(), findsNothing);
      expect(find.bySemanticsLabel(label), findsNothing);
      await tester.tapAt(center);
    }

    // Each center is already inside the expanding edge before the icon appears.
    await tester.pump(const Duration(milliseconds: 40));
    await tapHidden(toggle, '继续播放');
    expect(toggles, 0);
    await tester.pump(const Duration(milliseconds: 75));
    await tapHidden(close, '关闭播放');
    expect(find.bySemanticsLabel('继续播放'), findsOneWidget);
    await tester.tap(toggle);
    expect(toggles, 1);

    await tester.pump(const Duration(milliseconds: 330));
    expect(closes.single, 0);
    expect(find.bySemanticsLabel('关闭播放'), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(closes.single, 1);
  });

  testWidgets('the cover grows into a capsule without moving the controls', (
    tester,
  ) async {
    final closes = [0];
    await _pump(tester, closes: closes);
    final toggle = find.byKey(const ValueKey('audio-floating-toggle'));
    final resting = tester.getRect(toggle);
    expect(_edge(tester).width, _height);
    await tester.pump(const Duration(milliseconds: 75));
    expect(_edge(tester).width, inExclusiveRange(_height, _width - 24));
    expect(_edge(tester).trRadiusX, _height / 2);
    await tester.pumpAndSettle();
    expect(_edge(tester).width, _width - 24);
    expect(tester.getRect(toggle), resting);
    await _pump(tester, closes: closes, playing: true);
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.getRect(toggle).height, lessThan(resting.height));
    await tester.pumpAndSettle();
    expect(tester.getRect(toggle), resting);

    await _pump(tester, closes: closes, visible: false);
    await _pump(tester, closes: closes, visible: true);
    expect(_edge(tester).width, _height);
    await tester.pumpAndSettle();
    expect(_edge(tester).width, _width - 24);
    await tester.tap(find.byKey(const ValueKey('audio-floating-close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_edge(tester).width, inExclusiveRange(_height, _width - 24));
    await tester.pumpAndSettle();
    expect(_edge(tester).width, _height);
    expect(closes.single, 1);
  });

  testWidgets('static and high contrast modes present all controls at once', (
    tester,
  ) async {
    for (final mode in ['reduced', 'contrast', 'monochrome']) {
      await _pump(
        tester,
        closes: [0],
        highContrast: mode == 'contrast',
        reduceMotion: mode == 'reduced',
        monochrome: mode == 'monochrome',
      );
      expect(_edge(tester).width, _width - 24, reason: mode);
      expect(_positioned(tester).duration, Duration.zero, reason: mode);
      expect(find.bySemanticsLabel('继续播放').hitTestable(), findsOneWidget);
      expect(find.bySemanticsLabel('关闭播放').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('rests at the bottom-left with a 1dp inset', (tester) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes, bottomInset: 20);

    final placed = _positioned(tester);
    expect(placed.left, 1);
    expect(placed.top, _surface.height - _height - 18 - 20);
    expect(placed.width, _width);
    expect(placed.height, _height);
  });

  testWidgets('releasing on the right half snaps to the right edge', (
    tester,
  ) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes);
    expect(_positioned(tester).left, 1);

    await tester.drag(_pan, const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 250));

    final placed = _positioned(tester);
    expect(placed.left, _surface.width - 1 - _width);
    expect(placed.top, _surface.height - _height - 18);
  });

  testWidgets('maximum dock gap clears both edges and yields to keyboard', (
    t,
  ) async {
    await _pump(
      t,
      closes: [0],
      bottomInset: 72 + 40,
      viewPadding: const EdgeInsets.only(bottom: 16),
    );
    final top = _surface.height - _height - 18 - 16 - 112;
    expect(_positioned(t).top, top);
    await t.drag(_pan, const Offset(200, 0));
    await t.pumpAndSettle();
    expect(_positioned(t).left, _surface.width - 1 - _width);
    expect(_positioned(t).top, top);
    t.view.viewInsets = const FakeViewPadding(bottom: 310);
    await t.pumpAndSettle();
    expect(_positioned(t).top, _surface.height - _height - 18 - 310);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(_positioned(t).top, top);
  });

  testWidgets('releasing above the rest rect snaps back to 142dp', (
    tester,
  ) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes);

    await tester.drag(_pan, const Offset(0, -800));
    await tester.pump(const Duration(milliseconds: 250));

    final placed = _positioned(tester);
    expect(placed.top, 142);
    expect(placed.left, 1);
  });

  testWidgets('drag may reach -12dp but the rest position never does', (
    tester,
  ) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes);

    final gesture = await tester.startGesture(tester.getCenter(_pan));
    // The first move only crosses the drag threshold (onPanStart), so a
    // second move is what feeds the actual drag update.
    await gesture.moveBy(const Offset(-20, 0));
    await gesture.moveBy(const Offset(-400, 0));
    await tester.pump();
    expect(_positioned(tester).left, -12);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(_positioned(tester).left, 1);
  });

  testWidgets('close shrinks anchored left and reports after 300ms', (
    tester,
  ) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes);

    // Snap right first: a right-anchored shrink would be visible from here.
    await tester.drag(_pan, const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(_positioned(tester).left, _surface.width - 1 - _width);

    await tester.tap(find.byKey(const ValueKey('audio-floating-close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(closes[0], 0);

    final shrinking = tester.widget<Align>(
      find
          .descendant(of: find.byType(ClipRect), matching: find.byType(Align))
          .first,
    );
    expect(shrinking.alignment, Alignment.centerLeft);

    await tester.pump(const Duration(milliseconds: 200));
    expect(closes[0], 1);
    final shrunk = tester.widget<Align>(
      find
          .descendant(of: find.byType(ClipRect), matching: find.byType(Align))
          .first,
    );
    expect(shrunk.widthFactor, closeTo(_closeWidth / _width, 0.001));
  });

  testWidgets('reduced motion closes immediately and snaps without animation', (
    tester,
  ) async {
    final closes = <int>[0];
    await _pump(tester, closes: closes, reduceMotion: true);
    expect(_positioned(tester).duration, Duration.zero);

    await tester.drag(_pan, const Offset(200, 0));
    await tester.pump();
    final placed = _positioned(tester);
    expect(placed.duration, Duration.zero);
    expect(placed.left, _surface.width - 1 - _width);

    await tester.tap(find.byKey(const ValueKey('audio-floating-close')));
    await tester.pump();
    expect(closes[0], 1);
  });
}
