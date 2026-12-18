// 動畫審查的逐幀取樣：每一幀記「未取整的值」與「畫出的實體像素位置」。
//
// 用測試的固定時鐘（每格 `tester.pump(1/Hz 秒)`），不量真實時間；資料庫在
// 另一個 isolate，等資料時每格讓真的非同步工作跑一下（同 `survey_support`），
// 所以「哪一格資料到」不固定，曲線本身的序列固定。
//
//   MOTION_OUT=/var/tmp/motion-audit tool/flutter_test.sh --no-pub \
//     tool/animation_survey/motion_samples.dart
//   python3 -I tool/animation_survey/motion_curves.py --check /var/tmp/motion-audit/curves-dart.json
//
// `--plain-name curves` 只吐曲線表（不開 App）；`--plain-name 'reader 120'` 只跑一種幀率。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_controller.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/pixel_translation.dart';

import '../../test/support/app_harness.dart';
import '../../test/support/navigation_budget.dart';
import '../../test/support/screenshot.dart';

final String _outDir =
    Platform.environment['MOTION_OUT'] ?? '/var/tmp/motion-audit';

/// 曲線表：每條曲線在 0..1 取 1001 點，Python 的重寫拿來核對。
final Map<String, Curve> _curves = {
  'easeOutCubic': Curves.easeOutCubic,
  'easeInCubic': Curves.easeInCubic,
  'easeInOut': Curves.easeInOut,
  'easeInOutCubic': Curves.easeInOutCubic,
  'easeOut': Curves.easeOut,
  'easeIn': Curves.easeIn,
  'fastOutSlowIn': Curves.fastOutSlowIn,
  'legacyDecelerate': Easing.legacyDecelerate,
  'emphasizedDecelerate': Easing.emphasizedDecelerate,
  'emphasizedAccelerate': Easing.emphasizedAccelerate,
  'linearToEaseOut': Curves.linearToEaseOut,
  'telegram': const Cubic(0.23, 1.0, 0.32, 1.0),
  'decelerate': Curves.decelerate,
  'appSpring': AppMotion.springCurve,
  'easeInCubic.flipped': Curves.easeInCubic.flipped,
};

final Map<String, Curve> _appCurves = {
  'easeOutCubic': AppMotion.readerPageTurnCurve,
  'easeInCubic': AppCurves.easeInCubic,
  'easeInOut': AppCurves.easeInOut,
  'easeInOutCubic': AppCurves.easeInOutCubic,
  'easeOut': AppCurves.easeOut,
  'fastOutSlowIn': AppCurves.fastOutSlowIn,
  'legacyDecelerate': AppCurves.legacyDecelerate,
  'legacyAccelerate': AppCurves.legacyAccelerate,
  'emphasizedDecelerate': AppCurves.emphasizedDecelerate,
  'emphasized': AppCurves.easeInOutCubicEmphasized,
  'easeInCubic.flipped': AppMotion.exitReverseCurve,
};

/// 正文中央（叫出、收起選單）與右欄（翻下一頁）；點擊區域右欄下一頁。
const _centre = Offset(196, 420);
const _rightEdge = Offset(340, 420);
final String _tapGrid = [
  for (var row = 0; row < 3; row++) ...[
    ReaderTapAction.prevPage.code,
    ReaderTapAction.menu.code,
    ReaderTapAction.nextPage.code,
  ],
].join(',');

typedef _Probe = Map<String, num?> Function();

class _Sampler {
  _Sampler(this.tester, this.hz);

  final WidgetTester tester;
  final int hz;
  final Map<String, List<Map<String, num?>>> segments = {};

  Duration get frame => Duration(microseconds: (1e6 / hz).round());
  double get dpr => tester.view.devicePixelRatio;

  /// 做 [action]，之後逐格取樣 [frames] 格（第 0 列是動作後、第一格之前）。
  /// [onFrame] 在每格 pump 之前呼叫（手勢的每一步）。
  Future<void> record(
    String name,
    Future<void> Function() action,
    _Probe probe, {
    required int frames,
    Future<void> Function(int frame)? onFrame,
  }) async {
    final rows = <Map<String, num?>>[];
    await action();
    rows.add({'f': -1, ...probe()});
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (onFrame != null) await onFrame(i);
      await tester.pump(frame);
      rows.add({'f': i, ...probe()});
    }
    segments[name] = rows;
  }

  Future<void> save() async {
    await _writeJson('reader-$hz.json', {
      'hz': hz,
      'dpr': dpr,
      'transition': AppPageTransition.slide.name,
      'segments': segments,
    });
  }

  /// 不錄，只讓畫面停下（[ms] 毫秒的格數）。
  Future<void> idle(int ms) async {
    for (var t = 0; t < ms * 1000; t += frame.inMicroseconds) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(frame);
    }
  }
}

bool _glassAt(double shown) {
  final slides = find.byType(GlassSlide).evaluate();
  return slides.isNotEmpty &&
      slides.every((e) => (e.widget as GlassSlide).shown == shown);
}

/// 叫選單到 [shown]：狀態不對才點正文中央一下（不錄，只讓下一步的起點對）。
Future<void> _menu(_Sampler s, {required bool shown}) async {
  if (_glassAt(shown ? 1 : 0)) return;
  await s.tester.tapAt(_centre);
  await s.idle(600);
  expect(_glassAt(shown ? 1 : 0), isTrue, reason: '選單沒有${shown ? '打開' : '收起'}');
}

Finder get _textScroll => find.descendant(
  of: find.byType(ReaderTextView),
  matching: find.byType(CustomScrollView),
);

ReaderScrollPosition? _position(WidgetTester tester) {
  if (_textScroll.evaluate().isEmpty) return null;
  final view = tester.widget<CustomScrollView>(_textScroll);
  final c = view.controller;
  if (c == null || !c.hasClients) return null;
  return c.position as ReaderScrollPosition;
}

/// 正文：捲動位置（邏輯像素，未取整）與畫出的位置（實體像素，照
/// `RenderReaderPixelAlignment` 取整）。
Map<String, num?> _scrollProbe(WidgetTester tester) {
  final p = _position(tester);
  if (p == null) return {'raw': null, 'drawn': null};
  final dpr = tester.view.devicePixelRatio;
  return {
    'raw': p.pixels,
    'drawn': RenderReaderPixelAlignment.alignedPhysicalOffset(p.pixels * dpr),
    'turning': p.isPageTurning ? 1 : 0,
  };
}

/// 玻璃滑入：上方選單的 [GlassSlide.shown]（未取整）與畫出的上緣（實體像素）。
Map<String, num?> _menuProbe(WidgetTester tester) {
  final slides = find.byType(GlassSlide).evaluate().toList();
  final out = <String, num?>{};
  final dpr = tester.view.devicePixelRatio;
  for (final (i, e) in slides.indexed) {
    final w = e.widget as GlassSlide;
    final box = e.findRenderObject()! as RenderBox;
    // GlassSlide 自己的盒子不動；畫面上的位置是平移之後的孩子
    // （FractionalTranslation 底下那一層）。
    RenderBox? child;
    void visit(RenderObject o) {
      if (child != null) return;
      if (o is RenderFractionalTranslation) {
        child = o.child;
        return;
      }
      o.visitChildren(visit);
    }

    box.visitChildren(visit);
    final at = (child ?? box).localToGlobal(Offset.zero);
    out['shown$i'] = w.shown;
    out['edge$i'] = w.edge.index;
    out['x$i'] = at.dx * dpr;
    out['y$i'] = at.dy * dpr;
  }
  return out;
}

/// 換頁：最上層那一頁的路由進度（未取整）與畫出的左緣、上緣（實體像素）。
Map<String, num?> _routeProbe(WidgetTester tester, Type page) {
  final elements = find.byType(page, skipOffstage: false).evaluate();
  if (elements.isEmpty) return {'route': null, 'x': null};
  final e = elements.first;
  final route = pageRouteOf(e);
  final box = e.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset.zero);
  final dpr = tester.view.devicePixelRatio;
  return {'route': route?.animation?.value, 'x': at.dx * dpr, 'y': at.dy * dpr};
}

/// 目錄面板：平移比例（未取整）與畫出的左緣（實體像素）。
Map<String, num?> _panelProbe(WidgetTester tester) {
  final drawers = find.byType(Drawer).evaluate();
  if (drawers.isEmpty) return {'fraction': null, 'x': null};
  final shift = find.ancestor(
    of: find.byType(Drawer),
    matching: find.byType(PixelTranslation),
  );
  final fraction = shift.evaluate().isEmpty
      ? null
      : (shift.evaluate().first.widget as PixelTranslation).fraction.dx;
  final box = drawers.first.findRenderObject()! as RenderBox;
  return {
    'fraction': fraction,
    'x': box.localToGlobal(Offset.zero).dx * tester.view.devicePixelRatio,
    'width': box.size.width,
  };
}

Future<void> _writeJson(String name, Object data) async {
  final dir = Directory(_outDir)..createSync(recursive: true);
  File('${dir.path}/$name').writeAsStringSync(jsonEncode(data));
  // ignore: avoid_print
  print('MOTION 寫入 ${dir.path}/$name');
}

Future<void> _readerRun(WidgetTester tester, int hz) async {
  setUpPhone(tester);
  await tester.runAsync(() async {
    await setUpApp(
      prefs: {'themeMode': 'light', PreferKey.readerClickActions: _tapGrid},
      databaseInIsolate: true,
    );
    await seedLibrary();
    await seedSiteSource();
    await installFakeSite();
  });
  await pumpApp(tester);
  await rest(tester);
  final s = _Sampler(tester, hz);
  try {
    await _recordReader(tester, s);
  } finally {
    // 只寫一次，後面的步驟失敗也保留已完成的段落。
    try {
      await s.save();
    } finally {
      await tearDownApp(tester);
    }
  }
}

Future<void> _recordReader(WidgetTester tester, _Sampler s) async {
  final perSecond = s.hz;

  // 開書：書架推入閱讀器（預設換頁「平移」）。
  await s.record(
    'openReader',
    () => tester.tap(find.text('夜雨聽書').first),
    () => {..._routeProbe(tester, ReaderPage), ..._scrollProbe(tester)},
    frames: perSecond * 2,
  );
  await s.idle(1500);

  // 選單滑入、收起。
  await s.record(
    'menuIn',
    () => tester.tapAt(_centre),
    () => _menuProbe(tester),
    frames: (perSecond * 0.5).round(),
  );
  await s.idle(300);
  await s.record(
    'menuOut',
    () => tester.tapAt(_centre),
    () => _menuProbe(tester),
    frames: (perSecond * 0.35).round(),
  );
  await s.idle(300);

  // 點擊翻頁一次（預設速度「慢」0.4 秒）。
  await s.record(
    'pageTurn',
    () => tester.tapAt(_rightEdge),
    () => _scrollProbe(tester),
    frames: (perSecond * 0.6).round(),
  );
  await s.idle(500);

  // 連點兩下：第二下落在第一下時長的一半。
  final half = (perSecond * 0.2).round();
  await s.record(
    'pageTurnChained',
    () => tester.tapAt(_rightEdge),
    () => _scrollProbe(tester),
    frames: (perSecond * 0.9).round(),
    onFrame: (i) async {
      if (i == half) await tester.tapAt(_rightEdge);
    },
  );
  await s.idle(500);

  // 拖動後放手甩出：每格往上拖 [step] 邏輯像素，第 [hold] 格放手。
  const hold = 10;
  final step = 3000 / perSecond; // 每秒 3000 邏輯像素
  TestGesture? gesture;
  var stamp = Duration.zero;
  await s.record(
    'dragFling',
    () async {
      gesture = await tester.startGesture(
        const Offset(196, 640),
        kind: PointerDeviceKind.touch,
      );
    },
    () => _scrollProbe(tester),
    frames: perSecond * 2,
    onFrame: (i) async {
      if (i < hold) {
        stamp += s.frame;
        await gesture!.moveBy(Offset(0, -step), timeStamp: stamp);
      } else if (i == hold) {
        await gesture!.up(timeStamp: stamp + s.frame);
      }
    },
  );
  await s.idle(800);

  // 慢拖後放手（速度低於甩動門檻時直接停）。
  TestGesture? slow;
  var slowStamp = Duration.zero;
  final slowStep = 240 / perSecond; // 每秒 240 邏輯像素
  await s.record(
    'dragSlow',
    () async {
      slow = await tester.startGesture(
        const Offset(196, 640),
        kind: PointerDeviceKind.touch,
      );
    },
    () => _scrollProbe(tester),
    frames: perSecond,
    onFrame: (i) async {
      if (i < hold * 2) {
        slowStamp += s.frame;
        await slow!.moveBy(Offset(0, -slowStep), timeStamp: slowStamp);
      } else if (i == hold * 2) {
        await slow!.up(timeStamp: slowStamp + s.frame);
      }
    },
  );
  await s.idle(500);

  // 自動捲動（預設速度）兩秒：選單點「開始自動翻頁」。
  await _menu(s, shown: true);
  await s.record(
    'autoScroll',
    () => tester.tap(find.byTooltip('開始自動翻頁')),
    () => _scrollProbe(tester),
    frames: perSecond * 2,
  );
  await _menu(s, shown: true);
  await tester.tap(find.byTooltip('結束自動翻頁'));
  await s.idle(800);

  // 目錄面板打開、按返回收起。
  await _menu(s, shown: true);
  await s.record(
    'panelOpen',
    () => tester.tap(find.text('目錄').hitTestable()),
    () => _panelProbe(tester),
    frames: (perSecond * 0.6).round(),
  );
  await s.idle(300);
  await s.record(
    'panelClose',
    () => goBack(tester),
    () => _panelProbe(tester),
    frames: (perSecond * 0.6).round(),
  );
  await s.idle(800);

  // 返回書架。
  await _menu(s, shown: true);
  await s.record(
    'closeReader',
    () => tester.tap(find.byTooltip('返回').hitTestable()),
    () => {..._routeProbe(tester, ReaderPage)},
    frames: perSecond,
  );
  await s.idle(800);
  expect(find.byType(BookshelfPage), findsWidgets);
}

void main() {
  test('curves', () async {
    const n = 1000;
    await _writeJson('curves-dart.json', {
      for (final (group, curves) in [
        ('curves', _curves),
        ('appCurves', _appCurves),
      ])
        group: {
          for (final MapEntry(:key, :value) in curves.entries)
            key: [for (var i = 0; i <= n; i++) value.transform(i / n)],
        },
    });
  });

  group('reader', () {
    setUpAll(loadScreenshotFonts);
    for (final hz in const [120, 60]) {
      testWidgets('$hz', (tester) => _readerRun(tester, hz));
    }
  });
}
