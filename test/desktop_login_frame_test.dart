import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/widgets/desktop_login.dart';

void main() {
  testWidgets('resizing the login window preserves the page and read action', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var reads = 0;
    const page = TextField(key: ValueKey('embedded-page'));
    await tester.binding.setSurfaceSize(const Size(1024, 720));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: DesktopLoginFrame(
          hint: '请在番茄官方网页完成登录和验证，再点击“读取书架”。账号只用于读取。',
          onRead: () => reads++,
          child: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final state = tester.state(find.byWidget(page));
    await tester.binding.setSurfaceSize(const Size(340, 440));
    await tester.pumpAndSettle();
    expect(tester.state(find.byWidget(page)), same(state));
    final read = find.text('读取书架');
    await tester.ensureVisible(read);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(read).top,
      greaterThan(tester.getRect(find.byWidget(page)).bottom),
    );
    await tester.tap(read);
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(tester.takeException(), isNull);
  });
}
