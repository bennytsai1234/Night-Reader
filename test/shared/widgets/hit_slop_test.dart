import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

void main() {
  Widget host(Widget child) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: child),
  );

  Widget box({required VoidCallback onTap, Size size = const Size(40, 20)}) =>
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.fromSize(size: size),
      );

  testWidgets('a tap in the ring around the child counts, the layout stays', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      host(
        HitSlop(
          inflate: const EdgeInsets.all(6),
          child: box(onTap: () => taps++),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(HitSlop));
    expect(rect.size, const Size(40, 20));

    await tester.tapAt(rect.topLeft + const Offset(20, -5));
    await tester.tapAt(rect.bottomRight + const Offset(5, 5));
    await tester.tapAt(rect.centerLeft + const Offset(-5, 0));
    expect(taps, 3);

    await tester.tapAt(rect.topLeft + const Offset(20, -7));
    await tester.tapAt(rect.centerRight + const Offset(7, 0));
    expect(taps, 3);
  });

  testWidgets('toMinSize pads only the axis that is below the minimum', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      host(
        HitSlop.toMinSize(
          const Size(44, 44),
          child: box(onTap: () => taps++, size: const Size(60, 24)),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(HitSlop));

    await tester.tapAt(rect.center + const Offset(0, -21));
    await tester.tapAt(rect.center + const Offset(0, 21));
    expect(taps, 2);
    await tester.tapAt(rect.center + const Offset(0, 23));
    await tester.tapAt(rect.center + const Offset(34, 0));
    expect(taps, 2);
  });

  testWidgets('the ring hands the tap to what sits at the nearest edge', (
    tester,
  ) async {
    final taps = <String>[];
    await tester.pumpWidget(
      host(
        HitSlop(
          inflate: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              box(onTap: () => taps.add('a'), size: const Size(30, 20)),
              const SizedBox(width: 10),
              box(onTap: () => taps.add('b'), size: const Size(30, 20)),
            ],
          ),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(HitSlop));

    await tester.tapAt(rect.topLeft + const Offset(10, -3));
    await tester.tapAt(rect.topRight + const Offset(-10, -3));
    // 兩顆中間的空隙上方：邊上是空白，不算點到。
    await tester.tapAt(rect.topLeft + const Offset(35, -3));
    expect(taps, ['a', 'b']);
  });

  testWidgets('a tap in the ring still gives the child an in-bounds position', (
    tester,
  ) async {
    Offset? local;
    await tester.pumpWidget(
      host(
        HitSlop(
          inflate: const EdgeInsets.all(8),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) => local = details.localPosition,
            child: const SizedBox(width: 40, height: 20),
          ),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(HitSlop));
    await tester.tapAt(rect.topLeft + const Offset(10, -6));
    expect(local!.dx, closeTo(10, 0.01));
    expect(local!.dy, closeTo(0, 0.01));
  });
}
