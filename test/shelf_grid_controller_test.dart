import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/widgets/shelf/shelf_grid_controller.dart';

void main() {
  testWidgets('换列时跟随书籍和行内位置，手动滚动后改用新锚点', (tester) async {
    final controller = ShelfGridController();
    addTearDown(controller.dispose);
    final books = List.generate(120, (i) => i);

    Future<void> layout(int columns, double stride, List<int> items) async {
      await tester.pumpWidget(
        MaterialApp(
          home: GridView.builder(
            controller: controller.configure(
              columns: columns,
              stride: stride,
              count: items.length,
              keyAt: (i) => items[i],
            ),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: stride,
            ),
            itemCount: items.length,
            itemBuilder: (context, i) => Text('书籍${items[i]}'),
          ),
        ),
      );
      await tester.pump();
    }

    await layout(3, 100, books);
    controller.jumpTo(825);
    await tester.pump();
    // Book 24 moves from index 24 to 25, the start of row 5.
    final updated = [-1, ...books];
    await layout(5, 120, updated);
    expect(controller.offset, closeTo(5.25 * 120, .01));
    expect(tester.getTopLeft(find.text('书籍24')).dy, closeTo(-30, .01));

    controller.jumpTo(360);
    await tester.pump();
    await layout(3, 100, books);
    // Book 14 at index 15 is now in row 4.
    expect(controller.offset, closeTo(400, .01));

    // A removed anchor falls back to the successor and then the end.
    await layout(4, 100, books.where((i) => i != 14).toList());
    expect(controller.offset, closeTo(300, .01));
    await layout(6, 120, books.take(8).toList());
    expect(controller.offset, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
