import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';

class _Controller extends ReaderEpubController {
  final calls = <String>[];

  @override
  Future<void> nextPage() async => calls.add('next');

  @override
  Future<void> previousPage() async => calls.add('previous');
}

class _InterruptedTurn extends ReaderEpubController {
  _InterruptedTurn(this.code);
  final String code;

  @override
  Future<void> nextPage() async => throw PlatformException(code: code);
}

void main() {
  test(
    'changing or closing a document cancels only its obsolete turn',
    () async {
      Future<void> turn(String code) => _InterruptedTurn(code).turnPage(
        1,
        position: null,
        paged: true,
        automatic: false,
        onBoundary: () async =>
            fail('Cancelled turn retried at the chapter edge'),
      );
      for (final code in ['SUPERSEDED', 'STALE_DOCUMENT', 'CLOSED']) {
        await expectLater(turn(code), completes);
      }
      await expectLater(
        turn('NAVIGATION_TIMEOUT'),
        throwsA(isA<PlatformException>()),
      );
    },
  );

  for (final direction in [-1, 1]) {
    final edge = ReaderEpubPosition.fromJson({
      'pageIndex': direction < 0 ? 0 : 4,
      'pageCount': 5,
      'scroll': direction < 0 ? 0 : 800,
      'maxScroll': 800,
    });

    test(
      'manual paged turn $direction requests a native boundary snapshot',
      () async {
        final controller = _Controller();
        await controller.turnPage(
          direction,
          position: edge,
          paged: true,
          automatic: false,
          onBoundary: () async => fail('Skipped the outgoing page snapshot'),
        );
        expect(controller.calls, [direction < 0 ? 'previous' : 'next']);
      },
    );

    test(
      'scroll and automatic turn $direction wait for chapter loading',
      () async {
        for (final paged in [false, true]) {
          final controller = _Controller();
          final chapter = Completer<void>();
          var finished = false;
          final turn = controller
              .turnPage(
                direction,
                position: edge,
                paged: paged,
                automatic: paged,
                onBoundary: () => chapter.future,
              )
              .then((_) => finished = true);
          await Future<void>.delayed(Duration.zero);
          expect(finished, isFalse);
          expect(controller.calls, isEmpty);
          chapter.complete();
          await turn;
          expect(finished, isTrue);
        }
      },
    );
  }
}
