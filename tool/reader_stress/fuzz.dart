// 每個種子打亂一整套操作，參數在開書前固定。失敗後以同一初始狀態從短到長
// 重播觸發操作前的子序列，保留原順序，找出第一條重現同一缺陷的最短路徑。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/anchor/anchor_manager.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'bombard_change.dart';
import 'invariants.dart';
import 'sampling.dart';

const _actions = [
  'drag',
  'fling',
  'burst',
  'reverse',
  'page',
  'jump',
  'font',
  'style',
  'resize',
  'auto',
  'reopen',
  'scale',
];
const _display = 'display';
const _cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
const _replay = String.fromEnvironment('REPLAY_STEPS');
typedef _Record = Map<String, Object?>;

class _Run {
  _Run(this.tester, int seed)
    : scale = stressScale,
      chapter = 7 + Random(seed).nextInt(5),
      distance = .18 + Random(seed + 1).nextDouble() * .32,
      bursts = 2 + Random(seed + 2).nextInt(3);

  final WidgetTester tester;
  final int chapter, bursts;
  final double distance;
  late ReaderInteractionHarness reader;
  double scale;
  var size = readerTestSize;
  var style = readerTestStyle;
  bool kraft = false;
  double? reflowPosition;
  int frame = 0;
  final records = <_Record>[];
  final failures = <String, _Record>{};
  String action = 'open';
  ScrollPosition get position => reader.scrollPosition(tester);
  ReaderLocation get at => reader.runtime.state.visibleLocation;

  void issue(String? reason, [Object? detail]) {
    if (reason == null) return;
    failures.putIfAbsent(
      '$action/$reason',
      () => {
        'action': action,
        'frame': frame,
        'reason': reason,
        'detail': detail,
      },
    );
  }

  Future<void> open([ReaderLocation? location]) async {
    await tester.pumpWidget(const SizedBox.shrink());
    savedReaderProgress = null;
    reader = ReaderInteractionHarness(scale: scale);
    final book = stressBook(start: 3, at: location);
    await book.applyPresentation(spec: stressLayout(size, style));
    await reader.pumpReader(tester, customRuntime: book, waitForOpen: false);
    tester.view.physicalSize = size * scale;
    await present(tester, reader, style, kraft: kraft, duration: tickTime(1));
    await settle();
  }

  Future<void> settle() async {
    frame += await tester.pumpAndSettle(
      tickTime(1),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 20),
    );
    if (!reader.runtime.state.hasStableWorld ||
        find.byType(LoadingVeil).evaluate().isNotEmpty ||
        reader.runtime.pendingLocation != null ||
        position.isScrollingNotifier.value) {
      throw StateError('未停穩 $action');
    }
  }

  ReadingSample sample({Tops? heights}) {
    final blocks = visibleBlocks(tester, scale);
    issue(
      ReadingSample.coverage(blocks, tester.view.physicalSize.height),
      blocks,
    );
    final root = tester.renderObject<RenderReaderPixelAlignment>(
      find.byType(ReaderPixelAlignment),
    );
    final shift = root.child!.localToGlobal(Offset.zero, ancestor: root).dy;
    final tops = <Block, double>{
      for (final b in blocks)
        (b[0].toInt(), b[1].toInt()): b[2] / scale - shift,
    };
    final anchor = AnchorManager.anchorOffsetInViewport(size.height);
    (int, int, int)? line;
    for (final w in tester.widgetList<CachedBlockWidget>(
      find.byType(CachedBlockWidget),
    )) {
      final key = (w.blockKey.chapterIndex, w.blockKey.blockIndex);
      final top = tops[key];
      if (top == null) continue;
      if (heights != null) {
        final metrics = w.measurementStore.get(w.namespace, w.blockKey);
        if (metrics != null) heights[key] = metrics.height;
      }
      final entry = w.paragraphCache.acquireEntry(w.blockKey, w.epoch);
      if (entry == null) {
        issue('可見段落未排好', w.blockKey.toString());
      } else if (top <= anchor &&
          blocks.any(
            (b) =>
                b[0] == key.$1 &&
                b[1] == key.$2 &&
                b[3] / scale - shift > anchor,
          )) {
        final local = anchor - top + entry.localTop;
        for (final metric in entry.paragraph.computeLineMetrics()) {
          if (metric.baseline - metric.ascent <= local &&
              local < metric.baseline + metric.descent) {
            line = (key.$1, key.$2, metric.lineNumber);
          }
        }
      }
    }
    if (reflowPosition != position.pixels) reflowPosition = null;
    return ReadingSample(
      position.pixels,
      at,
      tops,
      line: line,
      reflowed: reflowPosition != null,
    );
  }

  Future<void> tick() async {
    frame++;
    await tester.pump(tickTime(frame) - tickTime(frame - 1));
  }

  Future<void> drag(List<double> steps, {bool fling = false}) async {
    final finger = await tester.createGesture();
    await finger.down(touch(tester), timeStamp: tickTime(frame));
    var previous = sample();
    for (final dy in steps) {
      final limit = position.maxScrollExtent;
      await finger.moveBy(Offset(0, -dy), timeStamp: tickTime(frame + 1));
      await tick();
      final next = sample();
      final problem = previous.movement(next, expected: dy);
      final known =
          action == 'burst' &&
          problem == '未跟手' &&
          (next.position - limit).abs() < .001 &&
          previous.position + dy > limit;
      issue(known ? '已知第 2 類，急捲到預排邊緣少走' : problem, {
        'from': previous,
        'to': next,
        'requested': dy,
        'limit': limit,
      });
      previous = next;
    }
    if (fling) {
      await finger.up(timeStamp: tickTime(frame + 1));
      await tick();
      if (!position.isScrollingNotifier.value) issue('甩動沒有慣性');
      while (position.isScrollingNotifier.value) {
        await tick();
        final next = sample();
        issue(previous.movement(next), [previous, next]);
        if (next.position < previous.position - .001) issue('慣性反向');
        previous = next;
      }
    } else {
      await finger.cancel();
      // cancel 仍可能交出速度。拖動組到此煞停，只有甩動組讓慣性走完。
      position.jumpTo(position.pixels);
    }
    await settle();
  }

  Future<void> auto() async {
    final controller = ReaderAutoPageController(
      runtime: reader.runtime,
      viewportController: reader.viewport,
      viewportExtent: () => size.height,
      autoPageSpeed: () => .35,
    );
    controller.start();
    try {
      for (int i = 0; i < 25; i++) {
        if (i == 10) controller.setPaused(true);
        if (i == 15) controller.setPaused(false);
        final previous = sample();
        final elapsed = tickTime(frame + 1) - tickTime(frame);
        await tick();
        final expected = i == 0 || i >= 10 && i <= 15
            ? 0.0
            : elapsed.inMicroseconds * .35 * size.height / 1e6;
        final next = sample();
        issue(previous.movement(next, expected: expected), [
          previous,
          next,
          expected,
        ]);
      }
    } finally {
      controller.dispose();
    }
    await settle();
  }

  Future<void> execute(String name) async {
    action = name;
    if ((name == 'scale' || name == _display) && at.charOffset == 0) {
      await drag([size.height * .413]);
      if (at.charOffset == 0) issue('切倍率前未進入正文');
    }
    final heights = name == 'scale' ? <Block, double>{} : null;
    final before = sample(heights: heights);
    // 操作結束的取樣同時供判讀與報告使用。中途的首拍仍分開量。
    late final after = sample();
    final h = size.height;
    switch (name) {
      case 'drag':
        await drag(List.filled(8, h * distance / 8));
      case 'reverse':
        await drag([...List.filled(6, h * .05), ...List.filled(5, -h * .05)]);
      case 'fling':
        await drag(List.filled(10, h * distance / 10), fling: true);
      case 'burst':
        await drag(List.filled(bursts, h * 2.5));
      case 'auto':
        await auto();
      case 'page':
        final turns = <Future<bool>>[];
        for (int i = 0; i < 3; i++) {
          turns.add(reader.viewport.moveToNextPage!());
          for (int j = 0; j < 6; j++) {
            await tick();
          }
        }
        await settle();
        final results = await Future.wait(turns);
        if (results.contains(false)) issue('連翻未完成', results);
        issue(
          before.movement(
            after,
            expected: 3 * (h - style.fontSize * style.effectiveLineHeight - 8),
          ),
          [before, after],
        );
      case 'jump':
        final jump = reader.runtime.jumpToChapter(chapter);
        await settle();
        await jump;
        if (at.chapterIndex != chapter ||
            at.charOffset != 0 ||
            !after.tops.containsKey((chapter, 0))) {
          issue('跳章落點錯誤', after);
        }
      case 'font':
      case 'resize':
      case 'style':
      case 'scale':
      case _display:
        if (name == 'font') style = style.copyWith(fontSize: 24);
        if (name == 'resize') size = const Size(320, 544);
        if (name == 'style') kraft = !kraft;
        final physical = tester.view.physicalSize;
        if (name == 'scale' || name == _display) scale = scale == 3 ? 2.625 : 3;
        final grid = heights == null
            ? null
            : before.regrid(
                heights,
                AnchorManager.anchorOffsetInViewport(size.height),
                scale,
              );
        // 系統「顯示大小」改變時面板實體尺寸不動，邏輯寬高和倍率同時變。
        if (name == _display) size = physical / scale;
        final changed = reader.runtime.applyPresentation(
          spec: stressLayout(size, style),
        );
        tester.view.devicePixelRatio = scale;
        tester.view.physicalSize = name == _display ? physical : size * scale;
        await present(
          tester,
          reader,
          style,
          kraft: kraft,
          duration: tickTime(1),
        );
        frame++;
        if (name == 'scale' || name == 'style') {
          final first = sample();
          issue(before.movement(first, restored: true, regridded: grid), [
            before,
            first,
          ]);
        }
        await settle();
        await changed;
        if (name == 'font' || name == 'resize' || name == _display) {
          reflowPosition = position.pixels;
        }
        final spec = reader.runtime.state.layoutSpec;
        if (spec.viewportSize != size ||
            spec.style.fontSize != style.fontSize ||
            screen(tester) != size) {
          issue('重排未生效');
        }
        final changedPage = name == _display ? sample() : after;
        if (at != before.location) issue('換版錨點改變', [before, changedPage]);
        if (name == _display) {
          await open(before.location);
          final fresh = after;
          issue(changedPage.movement(fresh, restored: true), [
            changedPage,
            fresh,
          ]);
        }
        if (name == 'scale' || name == 'style') {
          issue(before.movement(after, restored: true, regridded: grid), [
            before,
            after,
          ]);
        }
      case 'reopen':
        await reader.viewport.settleScroll!();
        final saved = ReaderLocation.fromJson(
          jsonDecode(reader.runtime.book.readerAnchorJson!)
              as Map<String, dynamic>,
        );
        if (saved != before.location) issue('存檔偏移', [before, saved.toJson()]);
        await open(saved);
        issue(before.movement(after, restored: true), [before, after]);
      default:
        throw ArgumentError(name);
    }
    records.add({
      'action': name,
      'frame': frame,
      'scale': scale,
      'size': [size.width, size.height],
      'font': style.fontSize,
      'kraft': kraft,
      'sample': after,
    });
  }

  Future<void> run(List<String> steps) async {
    try {
      await open();
      // 先離開章名，在有小數的位置開始，倍率切換才會經過取整。
      await drag([size.height * .413]);
      if (at.charOffset == 0) issue('開書後未進入正文');
      for (final step in steps) {
        await execute(step);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  }
}

Iterable<List<String>> subsets(List<String> steps, int length) sync* {
  if (length == 0) {
    yield [];
    return;
  }
  for (int i = 0; i <= steps.length - length; i++) {
    for (final tail in subsets(steps.sublist(i + 1), length - 1)) {
      yield [steps[i], ...tail];
    }
  }
}

Future<List<String>> shortest(
  List<String> steps,
  String action,
  Future<bool> Function(List<String>) fails,
) async {
  if (action == 'open') return [];
  final prefix = steps.takeWhile((s) => s != action).toList();
  for (int n = 0; n <= prefix.length; n++) {
    for (final part in subsets(prefix, n)) {
      final path = [...part, action];
      if (await fails(path)) return path;
    }
  }
  throw StateError('重播沒有重現 $action');
}

void main() {
  final out = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
  if (!longParagraphs || _cost <= 0 || out.path.isEmpty) {
    throw ArgumentError('請指定種子數、固定成本、長段落與輸出');
  }
  setUpAll(loadScreenshotFonts);
  for (final seed in stressSeeds.values) {
    final path = _replay.isEmpty
        ? (_actions.toList()
            ..shuffle(Random(seed))
            ..add(_display))
        : _replay.split(',');
    if (path.toSet().length != path.length ||
        !{..._actions, _display}.containsAll(path)) {
      throw ArgumentError('重播步驟無效');
    }
    testWidgets('混合操作 $seed', (tester) async {
      final file = File('${out.path}/fuzz-$seed.json');
      final run = _Run(tester, seed);
      final report = <_Record>[];
      var completed = false;
      void write() => file.writeAsStringSync(
        jsonEncode({
          'seed': seed,
          'completed': completed,
          'steps': path,
          'scale': stressScale,
          'cost': _cost,
          'environment': stressEnvironment,
          'chapter': run.chapter,
          'distance': run.distance,
          'bursts': run.bursts,
          'samples': run.records,
          'failures': report,
        }),
      );
      write();
      try {
        await run.run(path);
        for (final e in run.failures.entries) {
          final failure = e.value;
          report.add(failure);
          write();
          final shortestPath = await shortest(
            path,
            failure['action']! as String,
            (steps) async {
              final probe = _Run(tester, seed);
              await probe.run(steps);
              return probe.failures.containsKey(e.key);
            },
          );
          failure['shortest'] = shortestPath;
          debugPrintSynchronously(
            "FUZZ seed=$seed frame=${failure['frame']} ${failure['reason']} REPLAY_STEPS=${shortestPath.join(',')}",
          );
        }
        completed = true;
      } finally {
        write();
      }
      debugPrintSynchronously(
        'FUZZ seed=$seed ${run.records.length} 步，${report.length} 項異常',
      );
      expect(report, isEmpty, reason: file.path);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
