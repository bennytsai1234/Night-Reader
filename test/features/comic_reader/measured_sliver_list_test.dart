import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/comic_reader/measured_sliver_list.dart';

/// 數查了幾次高度表。
class _CountingOffsets extends ListBase<double> {
  _CountingOffsets(this._values);

  final List<double> _values;
  int reads = 0;

  @override
  int get length => _values.length;
  @override
  set length(int value) => throw UnsupportedError('只讀');
  @override
  double operator [](int index) {
    reads++;
    return _values[index];
  }

  @override
  void operator []=(int index, double value) => throw UnsupportedError('只讀');
}

/// 高低不一的 [count] 塊（100–500）。
double _extentOf(int index) => 100 + (index * 37 % 9) * 50;

List<double> _offsetsOf(int count) {
  final offsets = <double>[0];
  for (var i = 0; i < count; i++) {
    offsets.add(offsets.last + _extentOf(i));
  }
  return offsets;
}

Widget _app(Widget sliver, ScrollController controller) => MaterialApp(
  home: CustomScrollView(controller: controller, slivers: [sliver]),
);

SliverChildBuilderDelegate _blocks(int count) => SliverChildBuilderDelegate(
  (context, index) => SizedBox(key: ValueKey(index)),
  childCount: count,
);

void main() {
  // 框架換了寫法、又從第一塊往下加時，畫面看不出來，只有查表的次數會變多。
  testWidgets('捲到第五千塊時，一幀查高度表的次數和開頭一樣少', (tester) async {
    const count = 6000;
    final offsets = _CountingOffsets(_offsetsOf(count));
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _app(
        MeasuredSliverList(offsets: offsets, delegate: _blocks(count)),
        controller,
      ),
    );
    Future<int> mostReadsFrom(int index) async {
      controller.jumpTo(offsets[index]);
      await tester.pump();
      var most = 0;
      for (var i = 0; i < 60; i++) {
        offsets.reads = 0;
        controller.jumpTo(controller.offset + 25);
        await tester.pump();
        if (offsets.reads > most) most = offsets.reads;
      }
      return most;
    }

    final shallow = await mostReadsFrom(20);
    final deep = await mostReadsFrom(5000);
    expect(shallow, greaterThan(0));
    expect(deep, lessThanOrEqualTo(shallow + 40));
  });

  testWidgets('每一塊排在哪裡、捲得到哪裡，都和框架逐塊加總的清單相同', (tester) async {
    const count = 60;
    final offsets = _offsetsOf(count);
    final end = offsets.last - 600; // 測試畫面高 600。
    final stops = [
      // 剛好停在分界、差一點點、塊的中間，最後到底。
      for (var i = 0; i < count && offsets[i] < end; i += 3) ...[
        offsets[i],
        offsets[i] + 0.25,
        offsets[i] + _extentOf(i) / 2,
        // 分界剛好在畫面底。
        if (offsets[i] >= 600) offsets[i] - 600,
      ],
      end,
    ];

    Future<List<String>> play(Widget sliver) async {
      final controller = ScrollController();
      await tester.pumpWidget(_app(sliver, controller));
      final frames = <String>[];
      for (final stop in [...stops, ...stops.reversed]) {
        controller.jumpTo(stop);
        await tester.pump();
        final blocks = find.byWidgetPredicate(
          (w) => w is SizedBox && w.key is ValueKey<int>,
          skipOffstage: false,
        );
        frames.add(
          [
            '$stop ${controller.offset} ${controller.position.maxScrollExtent}',
            for (final block in blocks.evaluate())
              '${block.widget.key} '
                  '${tester.getRect(find.byWidget(block.widget, skipOffstage: false))}',
          ].join('\n'),
        );
      }
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      return frames;
    }

    final measured = await play(
      MeasuredSliverList(offsets: offsets, delegate: _blocks(count)),
    );
    final summed = await play(
      SliverVariedExtentList(
        itemExtentBuilder: (index, _) =>
            index < count ? _extentOf(index) : null,
        delegate: _blocks(count),
      ),
    );
    expect(measured, summed);
  });
}
