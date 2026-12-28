// 一列一項的組（GroupedSection.sliced）：樣子和整組一張卡片逐像素相同，
// 上百列時只建畫面附近的列。
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../../support/skeleton_match.dart';

const _page = ValueKey('page');

/// 拖著的手指最後停的地方。
Offset _finger = Offset.zero;

/// 每一列高度不一樣：一行、有副標題、有列首圖示高的。
Widget _row(int id, {bool swipe = true}) {
  final row = GroupedRow(
    title: '第 $id 列',
    subtitle: id % 3 == 1 ? '副標題 $id' : null,
    onTap: () {},
  );
  return swipe
      ? SwipeActions(
          key: ValueKey(id),
          trailing: [
            SwipeAction(
              label: '刪除',
              icon: Icons.delete_outline_rounded,
              color: AppTint.rust.color,
              onPressed: () {},
            ),
          ],
          child: row,
        )
      : row;
}

GroupedSection _section(
  Iterable<int> ids, {
  required bool sliced,
  Key? key,
  String? header,
}) => GroupedSection(
  key: key,
  header: header,
  sliced: sliced,
  children: [for (final id in ids) _row(id)],
);

/// 能拖的清單，兩種排法各用自己的 look。
class _Draggable extends StatefulWidget {
  const _Draggable({required this.ids, required this.sliced});

  final List<int> ids;
  final bool sliced;

  @override
  State<_Draggable> createState() => _DraggableState();
}

class _DraggableState extends State<_Draggable> {
  late List<int> ids = widget.ids;

  @override
  Widget build(BuildContext context) => SwipeActionsGroup(
    child: DragReorder(
      ids: ids,
      look: widget.sliced
          ? const DragReorderLook.slices(separatorIndent: AppGrouped.rowPadding)
          : const DragReorderLook.section(),
      onReorder: (move) => setState(() => ids = move.applyTo(ids, (id) => id)),
      child: GroupedListView(
        children: [
          GroupedSection(
            sliced: widget.sliced,
            separatorIndent: widget.sliced
                ? AppGrouped.rowPadding
                : DragReorderLook.sectionSeparator,
            children: [
              for (final id in ids)
                DragReorderItem(key: ValueKey(id), id: id, child: _row(id)),
            ],
          ),
        ],
      ),
    ),
  );
}

Widget _app(Widget list, {Brightness brightness = Brightness.light}) =>
    RepaintBoundary(
      key: _page,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(AppStyle.paper, brightness),
        home: Scaffold(body: list),
      ),
    );

Future<ByteData> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_page),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(
      pixelRatio: tester.view.devicePixelRatio,
    );
    final bytes = await image.toByteData();
    image.dispose();
    return bytes!;
  }))!;
}

/// 不一樣的像素數、最大的色差與範圍。
String? _difference(ByteData a, ByteData b, int width, {Rect? skip}) {
  if (a.lengthInBytes != b.lengthInBytes) return '大小不同';
  var count = 0, most = 0;
  var left = 1 << 30, top = 1 << 30, right = -1, bottom = -1;
  for (var at = 0; at < a.lengthInBytes; at += 4) {
    if (a.getUint32(at) == b.getUint32(at)) continue;
    if (skip?.contains(
          Offset((at ~/ 4 % width) + 0.5, (at ~/ 4 ~/ width) + 0.5),
        ) ??
        false) {
      continue;
    }
    count++;
    for (var c = 0; c < 4; c++) {
      final d = (a.getUint8(at + c) - b.getUint8(at + c)).abs();
      if (d > most) most = d;
    }
    final x = at ~/ 4 % width, y = at ~/ 4 ~/ width;
    if (x < left) left = x;
    if (x > right) right = x;
    if (y < top) top = y;
    if (y > bottom) bottom = y;
  }
  return count == 0
      ? null
      : '$count 個像素，最多差 $most，在 ($left,$top)-($right,$bottom)';
}

void main() {
  void setView(WidgetTester tester, double ratio) {
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = Size(
      (400 * ratio).floorToDouble(),
      (700 * ratio).floorToDouble(),
    );
    addTearDown(tester.view.reset);
  }

  Future<void> expectSame(
    WidgetTester tester,
    Widget Function({required bool sliced}) list, {
    Brightness brightness = Brightness.light,
    Future<void> Function()? act,
    Rect Function()? except,
    String reason = '',
  }) async {
    final shots = <ByteData>[];
    Rect? skip;
    for (final sliced in [false, true]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(list(sliced: sliced), brightness: brightness),
      );
      await act?.call();
      expect(
        find.byType(GroupedSliceItem).evaluate().isNotEmpty,
        sliced,
        reason: '要比的是兩種排法',
      );
      shots.add(await _pixels(tester));
      if (except?.call() case final rect?) {
        skip = skip?.expandToInclude(rect) ?? rect;
      }
    }
    final ratio = tester.view.devicePixelRatio;
    expect(
      _difference(
        shots[0],
        shots[1],
        tester.view.physicalSize.width.toInt(),
        skip: switch (skip) {
          final rect? => rect.topLeft * ratio & rect.size * ratio,
          null => null,
        },
      ),
      isNull,
      reason: reason,
    );
  }

  Future<TestGesture> drag(WidgetTester tester, int from, int to) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('第 $from 列')),
    );
    await tester.pump(kLongPressDelay);
    final target = tester.getCenter(find.text('第 $to 列'));
    _finger = target + Offset(0, to > from ? 8 : -8);
    await gesture.moveTo(_finger);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 1));
    return gesture;
  }

  group('和整組一張卡片逐像素相同', () {
    for (final ratio in [1.0, 2.625, 3.0]) {
      for (final brightness in Brightness.values) {
        testWidgets('密度 $ratio ${brightness.name}', (tester) async {
          setView(tester, ratio);
          for (final count in [1, 2, 6]) {
            for (final header in [null, '段落標題']) {
              await expectSame(
                tester,
                ({required sliced}) => GroupedListView(
                  children: [
                    const GroupedSection(children: [GroupedRow(title: '前一組')]),
                    _section(
                      Iterable.generate(count),
                      sliced: sliced,
                      header: header,
                    ),
                    _section(
                      Iterable.generate(3, (i) => 100 + i),
                      sliced: sliced,
                    ),
                  ],
                ),
                brightness: brightness,
                reason: '$count 列，標題 $header',
              );
            }
          }
        });
      }

      testWidgets('捲到中間、滑開一列 $ratio', (tester) async {
        setView(tester, ratio);
        await expectSame(
          tester,
          ({required sliced}) => SwipeActionsGroup(
            child: GroupedListView(
              children: [_section(Iterable.generate(30), sliced: sliced)],
            ),
          ),
          act: () async {
            await tester.drag(find.byType(ListView), const Offset(0, -313));
            await tester.pumpAndSettle();
            await tester.drag(find.text('第 10 列'), const Offset(-60, 0));
            await tester.pumpAndSettle();
          },
          // 滑開露出的動作停在半個像素上時，下緣那一排深淺差一點。
          except: () {
            final row = tester.getRect(
              find.ancestor(
                of: find.text('第 10 列'),
                matching: find.byType(SwipeActions),
              ),
            );
            return Rect.fromLTRB(
              row.left,
              row.bottom - 1,
              row.right,
              row.bottom + 1,
            );
          },
        );
      });

      // 拿起的那一張多出一條髮絲線的高度（0.5），只比它以外的地方。
      for (final (from, to) in [(3, 0), (2, 5)]) {
        testWidgets('拖動途中，浮起的列以外 $ratio：$from 到 $to', (tester) async {
          setView(tester, ratio);
          await expectSame(
            tester,
            ({required sliced}) => _Draggable(
              ids: [for (var i = 0; i < 6; i++) i],
              sliced: sliced,
            ),
            act: () => drag(tester, from, to),
            except: () => Rect.fromCenter(
              center: _finger,
              width: 800,
              height: AppGrouped.rowMinHeight + 24,
            ),
          );
        });
      }

      // 上一項略過浮起的列周圍，第一列讓位後補的分隔線剛好在裡面，另外看。
      testWidgets('第一列讓位到後面，上緣補上分隔線 $ratio', (tester) async {
        setView(tester, ratio);
        final lines = <double>[];
        for (final sliced in [false, true]) {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(
            _app(
              _Draggable(ids: [for (var i = 0; i < 6; i++) i], sliced: sliced),
            ),
          );
          final gesture = await drag(tester, 3, 0);
          final pixels = await _pixels(tester);
          final width = tester.view.physicalSize.width.toInt();
          // 文字與箭頭之間的空白處，最靠近文字、比上下都暗的那一排。
          int light(double y) => pixels.getUint8(
            ((y * ratio).round() * width + (250 * ratio).round()) * 4 + 2,
          );
          final top = tester.getTopLeft(find.text('第 0 列')).dy;
          lines.add(
            [
                  for (var y = top - 24; y < top; y += 1 / ratio)
                    if (light(y) < light(y - 2) - 5 &&
                        light(y) < light(y + 2) - 5)
                      y,
                ].lastOrNull ??
                -1,
          );
          await gesture.cancel();
          await tester.pumpAndSettle();
        }
        expect(lines.first, isNot(-1), reason: '整組一張卡片時有這條線');
        expect(lines.last, closeTo(lines.first, 1));
      });

      for (final (from, to) in [(0, 2), (3, 0), (2, 5), (5, 3)]) {
        testWidgets('拖動放下後 $ratio：$from 到 $to', (tester) async {
          setView(tester, ratio);
          await expectSame(
            tester,
            ({required sliced}) => _Draggable(
              ids: [for (var i = 0; i < 6; i++) i],
              sliced: sliced,
            ),
            act: () async {
              final gesture = await drag(tester, from, to);
              await gesture.up();
              await tester.pumpAndSettle();
              expect(
                tester.state<_DraggableState>(find.byType(_Draggable)).ids,
                [for (var i = 0; i < 6; i++) i]
                  ..remove(from)
                  ..insert(to, from),
              );
            },
          );
        });
      }
    }
  });

  group('上百列', () {
    int built() =>
        find.byType(GroupedRow, skipOffstage: false).evaluate().length;

    Future<void> open(WidgetTester tester, Widget list) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => Scaffold(body: list)),
              ),
              child: const Text('開啟'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('開啟'));
      await tester.pump();
    }

    testWidgets('進場後只建畫面附近的列，捲到底再捲回來也不會越留越多', (tester) async {
      setView(tester, 1);
      await open(
        tester,
        SwipeActionsGroup(
          child: GroupedListView(
            children: [_section(Iterable.generate(300), sliced: true)],
          ),
        ),
      );
      var most = 0;
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (built() > most) most = built();
      }
      expect(find.byType(GroupedListSkeleton), findsNothing);
      // 兩個畫面放得下 32 列最矮的列。
      expect(most, inInclusiveRange(12, 32));

      final list = find.byType(ListView);
      for (var i = 0; i < 60; i++) {
        await tester.drag(list, const Offset(0, -500));
        await tester.pump();
        expect(built(), lessThan(64), reason: '往下第 $i 次');
      }
      await tester.pumpAndSettle();
      expect(find.text('第 299 列'), findsOneWidget);
      for (var i = 0; i < 60; i++) {
        await tester.drag(list, const Offset(0, 500));
        await tester.pump();
        expect(built(), lessThan(64), reason: '往上第 $i 次');
      }
      await tester.pumpAndSettle();
      expect(find.text('第 0 列'), findsOneWidget);
    });

    testWidgets('進場的骨架和攤開的內容一樣', (tester) async {
      setView(tester, 1);
      await open(
        tester,
        GroupedListView(
          children: [
            _section(Iterable.generate(5), sliced: true, header: '標題'),
          ],
        ),
      );
      final list = find.byType(GroupedListView, skipOffstage: false);
      final route = ModalRoute.of(tester.element(list))!;
      while (!route.animation!.isCompleted) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final skeleton = skeletonLayoutOf(
        tester,
        find.descendant(of: list, matching: find.byType(SkeletonShapes)),
      );
      expect(skeleton.cards, hasLength(1));
      await tester.pumpAndSettle();
      final content = contentLayoutOf(tester, list);
      expect(content.cards, hasLength(1), reason: '五段接成一張卡片');
      expect(
        skeletonMismatches(skeleton, content, visible: tester.getRect(list)),
        isEmpty,
      );
    });

    testWidgets('刪掉頭、尾的列，圓角換到新的頭尾，其他列不重建', (tester) async {
      setView(tester, 1);
      Widget list(Iterable<int> ids) =>
          _app(GroupedListView(children: [_section(ids, sliced: true)]));
      await tester.pumpWidget(list([0, 1, 2, 3]));
      final kept = tester.element(find.text('第 1 列'));
      await tester.pumpWidget(list([1, 2]));
      final slices = tester
          .widgetList<GroupedSliceItem>(find.byType(GroupedSliceItem))
          .toList();
      expect([for (final s in slices) (s.index, s.count)], [(0, 2), (1, 2)]);
      expect(identical(tester.element(find.text('第 1 列')), kept), isTrue);
    });

    testWidgets('推入的頁面進場後刪掉第一列，其他列不重建', (tester) async {
      setView(tester, 1);
      final ids = ValueNotifier([for (var i = 0; i < 200; i++) i]);
      addTearDown(ids.dispose);
      await open(
        tester,
        ValueListenableBuilder(
          valueListenable: ids,
          builder: (context, ids, _) =>
              GroupedListView(children: [_section(ids, sliced: true)]),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(GroupedListSkeleton), findsNothing);
      final kept = tester.element(find.text('第 5 列'));
      ids.value = ids.value.sublist(1);
      await tester.pumpAndSettle();
      expect(find.text('第 0 列'), findsNothing);
      expect(identical(tester.element(find.text('第 5 列')), kept), isTrue);
    });

    testWidgets('拖著高列到畫面下緣，原本在畫面外的矮列也要畫進來', (tester) async {
      setView(tester, 1);
      final ids = List.generate(100, (i) => i);
      await tester.pumpWidget(
        _app(
          DragReorder(
            ids: ids,
            look: const DragReorderLook.slices(),
            onReorder: (_) {},
            child: GroupedListView(
              children: [
                GroupedSection(
                  sliced: true,
                  children: [
                    for (final id in ids)
                      DragReorderItem(
                        key: ValueKey(id),
                        id: id,
                        child: ColoredBox(
                          color: const Color(0xFF008844),
                          child: SizedBox(height: id == 0 ? 160 : 50),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(const Offset(200, 10));
      await tester.pump(kLongPressDelay);
      await gesture.moveTo(const Offset(200, 650));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // 原本在 710 到 760 的列讓位 160，現在應該在 550 到 600。
      final pixels = await _pixels(tester);
      expect(pixels.getUint32((575 * 400 + 200) * 4), 0x008844FF);
      await gesture.cancel();
      await tester.pumpAndSettle();
    });

    testWidgets('拿起的列拖到畫面外很遠的地方放得下', (tester) async {
      setView(tester, 1);
      await tester.pumpWidget(
        _app(_Draggable(ids: [for (var i = 0; i < 200; i++) i], sliced: true)),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('第 1 列')),
      );
      await tester.pump(kLongPressDelay);
      await gesture.moveTo(const Offset(200, 690));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      for (var i = 0; i < 2000 && position.pixels < 2500; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(position.pixels, greaterThanOrEqualTo(2500));
      expect(built(), lessThan(64));
      await gesture.moveTo(const Offset(200, 350));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();
      final ids = tester.state<_DraggableState>(find.byType(_Draggable)).ids;
      expect(ids.indexOf(1), greaterThan(30));
      expect(ids, hasLength(200));
      expect(tester.takeException(), isNull);
    });
  });
}

const kLongPressDelay = Duration(milliseconds: 600);
