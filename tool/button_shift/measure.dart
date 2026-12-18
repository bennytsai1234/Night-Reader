// 由工具啟用，借用動畫錄影的操作與資料，量測結果獨立寫檔。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_labeled_row.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';

import '../../test/support/app_harness.dart';
import '../../test/support/layout_dump.dart';
import '../../test/support/navigation_budget.dart';

final _output = Platform.environment['NR_BUTTON_SHIFT'];
bool get measureButtons => _output != null;
final _shots =
    Platform.environment['NR_BUTTON_SHOTS']?.split(',').toSet() ??
    const <String>{};
final _withMarks = Platform.environment['NR_WITH_MARKS'] == '1';

Future<void> seedMarks() async {
  if (!_withMarks) return;
  await getIt<BookmarkDao>().upsertAll([
    Bookmark(
      id: 1,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterTitle: kChapterTitles.first,
      excerpt: '雨夜書鋪',
    ),
  ]);
  await getIt<HighlightDao>().upsertAll([
    Highlight(
      id: 2,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterTitle: kChapterTitles.first,
      quote: '一匣手抄書稿',
    ),
  ]);
}

const _tick = Duration(microseconds: 8333);

/// 按下當下才取起點，避開事前為了找按鈕做的捲動。連操作裡自己推的格也記錄。
Future<void> measureStep(
  WidgetTester tester, {
  required String area,
  required String key,
  required String label,
  required Future<void> Function() action,
  required bool Function() until,
  required bool Function() quiet,
  required Future<void> Function(int)? onFrame,
  required int minFrames,
}) async {
  await _record(
    tester,
    area,
    key,
    label,
    action,
    until,
    onFrame: onFrame,
    minFrames: minFrames,
  );
  await _visitSegments(tester, area, key, quiet);
  if (key == 'reader21') {
    await _visitCustomTimer(tester, area, quiet);
  }
  // 搜尋頁右上的找書深度只切選項，留在草稿。
  if (key == 'search02') {
    await _record(
      tester,
      area,
      'findOpen',
      '打開 AI 找書',
      () => tester.tap(find.byTooltip('AI 找書')),
      quiet,
    );
    await _visitSegments(tester, area, 'find', quiet);
    await _record(
      tester,
      area,
      'findBack',
      '回到搜尋',
      () => goBack(tester),
      quiet,
    );
  }
}

// 自訂在固定選項的下一列。包含直接調整、跨到三位數與還原。
Future<void> _visitCustomTimer(
  WidgetTester tester,
  String area,
  bool Function() quiet,
) async {
  final section = find.byType(SleepTimerSection);
  final timer = tester.widget<SleepTimerSection>(section).timer;
  final initial = timer.option.label;
  final minutes = timer.customMinutes;
  Future<void> tap(String key, String label, Finder target) => _record(
    tester,
    area,
    'timer$key',
    label,
    () => tester.tap(target),
    quiet,
    save: true,
  );
  Finder button(String label) =>
      find.descendant(of: section, matching: find.text(label));
  Future<void> enter(String key, int value) async {
    await tap('${key}Open', '點分鐘數', button('${timer.customMinutes} 分鐘'));
    await tester.enterText(find.byType(EditableText), '$value');
    await tap(key, '輸入 $value 分鐘', find.text('確定'));
  }

  await tap('Custom', '選自訂', button('自訂'));
  await tap('Off', '關閉定時', button('關閉'));
  await tap(
    'Plus',
    '加一分鐘',
    find.descendant(of: section, matching: find.byIcon(Icons.add_rounded)),
  );
  await tap(
    'Minus',
    '減一分鐘',
    find.descendant(of: section, matching: find.byIcon(Icons.remove_rounded)),
  );
  await enter('Long', 180);
  await enter('Restore', minutes);
  await tap('Back', '定時切回$initial', button(initial));
}

Future<void> _record(
  WidgetTester tester,
  String area,
  String key,
  String label,
  Future<void> Function() action,
  bool Function() until, {
  Future<void> Function(int)? onFrame,
  int minFrames = 20,
  bool save = false,
}) async {
  final probe = _Probe(tester, key);
  final router = tester.binding.pointerRouter;
  router.addGlobalRoute(probe.pointer);
  try {
    await action();
    var tail = 0;
    for (var frame = 0; frame < 600 && tail < 31; frame++) {
      await onFrame?.call(frame);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(_tick);
      // 第 0 格 pump 後已走完一格。等條件成立後再完整觀察 30 格。
      if (tail > 0 || (frame + 1 >= minFrames && until())) tail++;
    }
    await rest(tester);
    await probe.finish(area, label, tail < 31, save);
  } finally {
    router.removeGlobalRoute(probe.pointer);
    probe.dispose();
  }
}

// 在原本的操作之間把畫面上的分頁逐一切過再切回，不改動原本的錄影。
final _visited = <String>{};
Future<void> _visitSegments(
  WidgetTester tester,
  String area,
  String key,
  bool Function() quiet,
) async {
  final bars = find
      .byWidgetPredicate((w) => w is GlassSegmented)
      .hitTestable()
      .evaluate()
      .toList();
  for (final bar in bars) {
    if (!bar.mounted) continue;
    final widget = bar.widget as GlassSegmented;
    final options = widget.segments.where((s) => s.enabled).toList();
    final row = bar.findAncestorWidgetOfExactType<GroupedLabeledRow>();
    final names = [
      if (row != null) row.label,
      options.map((s) => s.label).join('、'),
    ].join(' ');
    if (options.length < 2 || !_visited.add(names)) continue;
    final start = options.where((s) => s.value == widget.selected).firstOrNull;
    if (start == null) {
      _write({'area': area, 'key': key, 'missed': names});
      continue;
    }
    final index = _visited.length;
    var i = 0;
    for (final option in options) {
      if (option == start) continue;
      for (final target in [option, start]) {
        final finder = find
            .descendant(
              of: find.byElementPredicate((e) => identical(e, bar)),
              matching: find.text(target.label),
            )
            .hitTestable();
        if (!bar.mounted || finder.evaluate().length != 1) {
          _write({
            'area': area,
            'key': key,
            'missed': '$names → ${target.label}',
          });
          break;
        }
        await _record(
          tester,
          area,
          '${key}tabVisit${index}_${++i}',
          '$names → ${target.label}',
          () => tester.tap(finder),
          quiet,
          save: true,
        );
        if (!bar.mounted ||
            (bar.widget as GlassSegmented).selected != target.value) {
          _write({
            'area': area,
            'key': key,
            'missed': '$names → ${target.label} 未選到',
          });
          break;
        }
      }
    }
  }
}

void _write(Map<String, Object?> data) {
  File('$_output/steps.jsonl')
      .writeAsStringSync('${jsonEncode(data)}\n', mode: FileMode.append);
}

List<double> _xy(Offset p) => [p.dx, p.dy];

String _name(SemanticsData data) =>
    (data.label.isEmpty ? data.tooltip : data.label).replaceAll('\n', ' ');

class _Probe {
  _Probe(this.tester, this.key);
  final WidgetTester tester;
  final String key;
  final controls = <int, _Track>{};
  final byName = <String, _Track?>{};
  final labels = <RenderParagraph, _Track>{};
  final frames = <int, ui.Scene>{};
  int frame = 0;
  bool active = false;
  bool drag = false;
  int presses = 0;
  Offset? down;

  ui.Scene _capture() {
    final view = tester.binding.renderViews.first;
    return (view.debugLayer! as OffsetLayer).buildScene(ui.SceneBuilder());
  }

  void pointer(PointerEvent event) {
    if (event is PointerMoveEvent &&
        down != null &&
        (event.position - down!).distance > kTouchSlop) {
      drag = true;
    }
    if (event is! PointerDownEvent) return;
    dispose();
    controls.clear();
    byName.clear();
    labels.clear();
    presses++;
    frame = 0;
    down = event.position;
    drag = false;
    var smallest = double.infinity;
    _Track? target;
    visitTappables(tester, (node, data, rect, tap, longPress) {
      final name = _name(data);
      final item = controls[node.id] = _Track(name, rect.center);
      if (name.isNotEmpty) {
        byName.update(name, (_) => null, ifAbsent: () => item);
      }
      final area = rect.width * rect.height;
      if (rect.contains(event.position) && area < smallest) {
        smallest = area;
        target = item;
      }
    });
    target?.pressed = true;
    if (controls.isEmpty) return;
    // 一段文字也可能是圖示字型。沿著實際的繪製物件追蹤，避免同名按鈕對錯。
    for (final element in find.byType(RichText).evaluate()) {
      final p = element.renderObject;
      if (p is! RenderParagraph ||
          !p.attached ||
          !p.hasSize ||
          p.size.isEmpty) {
        continue;
      }
      final center = p.localToGlobal(p.size.center(Offset.zero));
      for (RenderObject? ro = p; ro != null; ro = ro.parent) {
        final owner = controls[ro.debugSemantics?.id];
        if (owner == null) continue;
        labels[p] = _Track(
          owner.name,
          center,
          control: owner,
          text: p.text.toPlainText(),
        );
        break;
      }
    }
    active = true;
    frames[0] = _capture();
    final generation = presses;
    void observe(Duration time) {
      if (!active || generation != presses) return;
      _sample();
      tester.binding.addPostFrameCallback(observe);
    }

    tester.binding.addPostFrameCallback(observe);
  }

  void _sample() {
    frame++;
    for (final item in controls.values) {
      item.current = null;
    }
    // 同列少一顆時，後面的按鈕可能接手前一顆的節點。
    // 先配原節點，再用前後都唯一的名稱找回換了節點的按鈕。
    final moved = <_Track, Offset?>{};
    visitTappables(tester, (node, data, rect, tap, longPress) {
      final item = controls[node.id];
      if (item == null) return;
      final name = _name(data);
      if (item.name == name || !byName.containsKey(name)) {
        item.update(frame, rect.center);
      } else {
        final previous = byName[name];
        if (previous != null) {
          moved.update(previous, (_) => null, ifAbsent: () => rect.center);
        }
      }
    });
    moved.forEach((item, center) {
      if (item.current == null && center != null) item.update(frame, center);
    });
    labels.forEach((p, item) {
      if (item.control!.current == null ||
          !p.attached ||
          !p.hasSize ||
          item.text != p.text.toPlainText()) {
        item.current = null;
        return;
      }
      item.update(frame, p.localToGlobal(p.size.center(Offset.zero)));
    });
    if (drag) return;
    final peaks = {
      for (final item in _items)
        if (item.peak != 0) item.peak,
    };
    if (peaks.contains(frame)) frames[frame] = _capture();
    for (final i in frames.keys.toList()) {
      if (i != 0 && !peaks.contains(i)) frames.remove(i)!.dispose();
    }
  }

  Iterable<_Track> get _items => controls.values.followedBy(labels.values);

  Future<void> finish(
    String area,
    String label,
    bool timeout,
    bool save,
  ) async {
    active = false;
    final images = <int>{};
    if (!drag && frames.isNotEmpty) {
      images.addAll(
        _items
            .where((t) => t.current != null && t.peak != 0)
            .map((t) => t.peak),
      );
      if (images.isNotEmpty || save || _shots.contains(key)) {
        images.addAll([0, frame]);
        frames.putIfAbsent(frame, _capture);
        await tester.runAsync(() async {
          for (final i in images) {
            final size = tester.view.physicalSize;
            final image = await frames[i]!.toImage(
              size.width.ceil(),
              size.height.ceil(),
            );
            try {
              final data = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File('$_output/$key-$i.png')
                  .writeAsBytes(data!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          }
        });
      }
    }
    _write({
      'area': area,
      'key': key,
      'label': label,
      'frames': frame,
      'images': images.toList(),
      'timeout': timeout,
      'presses': presses,
      'drag': drag,
      'ratio': tester.view.devicePixelRatio,
      'items': _items.map((t) => t.json()).toList(),
    });
    // ignore: avoid_print
    print(
      'SHIFT $area/$key $label ${controls.length} 顆 ${labels.length} 段 ${images.length} 圖',
    );
  }

  void dispose() {
    active = false;
    for (final image in frames.values) {
      image.dispose();
    }
    frames.clear();
  }
}

class _Track {
  _Track(this.name, this.origin, {this.text, this.control});
  final _Track? control;
  final String name;
  final String? text;
  final Offset origin;
  bool pressed = false;
  Offset? current;
  int peak = 0;
  Offset largest = Offset.zero;
  double dx = 0, dy = 0;
  void update(int frame, Offset center) {
    if (!center.isFinite) {
      current = null;
      return;
    }
    current = center - origin;
    if (current!.dx.abs() > dx.abs()) dx = current!.dx;
    if (current!.dy.abs() > dy.abs()) dy = current!.dy;
    if (current!.distanceSquared > largest.distanceSquared &&
        current!.distance >= 0.01) {
      peak = frame;
      largest = current!;
    }
  }

  Map<String, Object?> json() => {
    'name': name,
    'text': ?text?.replaceAll('\n', ' '),
    'pressed': control?.pressed ?? pressed,
    'start': _xy(origin),
    'peak': peak,
    'delta': _xy(largest),
    'axes': [dx, dy],
    'end': current == null ? null : _xy(current!),
  };
}
