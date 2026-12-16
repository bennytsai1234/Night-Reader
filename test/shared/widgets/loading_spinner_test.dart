import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

Widget _app(Widget child, {bool disableAnimations = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  group('LoadingSpinner', () {
    testWidgets('平常是轉圈', (tester) async {
      await tester.pumpWidget(_app(const LoadingSpinner()));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.autorenew_rounded), findsNothing);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
    });

    testWidgets('移除動畫時是靜止圖示、沒有排著的動畫幀', (tester) async {
      await tester.pumpWidget(
        _app(const LoadingSpinner(), disableAnimations: true),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.autorenew_rounded), findsOneWidget);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('App 開著時切換移除動畫，跟著即時換', (tester) async {
      await tester.pumpWidget(_app(const LoadingSpinner(size: 18)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(
        _app(const LoadingSpinner(size: 18), disableAnimations: true),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.autorenew_rounded), findsOneWidget);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pumpWidget(_app(const LoadingSpinner(size: 18)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.autorenew_rounded), findsNothing);
    });

    for (final size in <double?>[null, 12, 16, 18, 22, 24]) {
      testWidgets('兩種樣子佔一樣大（大小 $size）', (tester) async {
        Future<Size> sizeOf({required bool disableAnimations}) async {
          await tester.pumpWidget(
            _app(
              LoadingSpinner(size: size),
              disableAnimations: disableAnimations,
            ),
          );
          return tester.getSize(find.byType(LoadingSpinner));
        }

        final spinning = await sizeOf(disableAnimations: false);
        final still = await sizeOf(disableAnimations: true);
        expect(spinning, Size.square(size ?? LoadingSpinner.defaultSize));
        expect(still, spinning);
      });
    }

    testWidgets('外面強制給更大的固定尺寸時，兩種樣子都排得出來', (tester) async {
      for (final disableAnimations in [false, true]) {
        await tester.pumpWidget(
          _app(
            const SizedBox.square(
              dimension: 60,
              child: LoadingSpinner(size: 18, strokeWidth: 2),
            ),
            disableAnimations: disableAnimations,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(LoadingSpinner)),
          const Size.square(60),
        );
      }
    });

    testWidgets('沒給顏色時兩種樣子同色', (tester) async {
      await tester.pumpWidget(_app(const LoadingSpinner()));
      final context = tester.element(find.byType(LoadingSpinner));
      final primary = Theme.of(context).colorScheme.primary;
      final spinner = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(spinner.color, isNull, reason: '轉圈沒給色時用主色');

      await tester.pumpWidget(
        _app(const LoadingSpinner(), disableAnimations: true),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.autorenew_rounded));
      expect(icon.color, primary);
    });

    testWidgets('給了顏色時兩種樣子同色', (tester) async {
      const color = Color(0xFF884422);
      await tester.pumpWidget(_app(const LoadingSpinner(color: color)));
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .color,
        color,
      );
      await tester.pumpWidget(
        _app(const LoadingSpinner(color: color), disableAnimations: true),
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.autorenew_rounded)).color,
        color,
      );
    });

    for (final label in <String?>['正在載入分類', null]) {
      testWidgets('兩種樣子的語意一樣（標籤 $label）', (tester) async {
        final handle = tester.ensureSemantics();
        Future<SemanticsData> semanticsOf({
          required bool disableAnimations,
        }) async {
          await tester.pumpWidget(
            _app(
              LoadingSpinner(semanticsLabel: label),
              disableAnimations: disableAnimations,
            ),
          );
          return tester
              .getSemantics(find.byType(LoadingSpinner))
              .getSemanticsData();
        }

        final spinning = await semanticsOf(disableAnimations: false);
        final still = await semanticsOf(disableAnimations: true);
        expect(spinning.role, SemanticsRole.loadingSpinner);
        expect(still.role, spinning.role);
        expect(still.label, spinning.label);
        expect(still.label, label ?? '');
        handle.dispose();
      });
    }

    testWidgets('外層語意加內層排除時只念外層', (tester) async {
      final handle = tester.ensureSemantics();
      for (final disableAnimations in [false, true]) {
        await tester.pumpWidget(
          _app(
            Semantics(
              container: true,
              liveRegion: true,
              label: '正在載入日誌',
              child: const ExcludeSemantics(child: LoadingSpinner()),
            ),
            disableAnimations: disableAnimations,
          ),
        );
        expect(find.bySemanticsLabel('正在載入日誌'), findsOneWidget);
        final data = tester
            .getSemantics(find.byType(LoadingSpinner))
            .getSemanticsData();
        expect(data.label, '正在載入日誌');
        expect(data.role, isNot(SemanticsRole.loadingSpinner));
      }
      handle.dispose();
    });
  });

  group('圖形大小', () {
    // 測試環境預設把圖示畫成方塊，載入真的 Material 圖示字型才量得到字形。
    setUpAll(() async {
      final root = Platform.environment['FLUTTER_ROOT']!;
      final dir = '$root/bin/cache/artifacts/material_fonts';
      final path = [
        '$dir/MaterialIcons-Regular.otf',
        '$dir/materialicons-regular.otf',
      ].firstWhere((path) => File(path).existsSync());
      await (FontLoader('MaterialIcons')..addFont(
            Future.value(ByteData.sublistView(File(path).readAsBytesSync())),
          ))
          .load();
    });

    // 轉圈畫滿一圈時的筆畫外緣，和靜止圖示整個圖形（含箭頭尖端）的可見外緣。
    for (final (size, stroke) in <(double?, double?)>[
      (12, 2),
      (16, 2),
      (18, 2),
      (22, 2),
      (24, 2.5),
      (36, 2),
      (null, null),
    ]) {
      testWidgets('靜止圖示看起來和轉圈一樣大（大小 $size、線寬 $stroke）', (tester) async {
        final box = size ?? LoadingSpinner.defaultSize;
        final ring = await _inkBounds(
          tester,
          SizedBox.square(
            dimension: box,
            child: CircularProgressIndicator(
              value: 1,
              strokeWidth: stroke,
              color: Colors.black,
            ),
          ),
        );
        final still = await _inkBounds(
          tester,
          LoadingSpinner(size: size, strokeWidth: stroke, color: Colors.black),
          disableAnimations: true,
        );
        expect(ring.width, greaterThan(box), reason: '轉圈的筆畫跨在外框上');
        // 上下兩個箭頭尖端是圖形最長的一邊：各自貼齊轉圈外緣，差在 1 像素以內；
        // 左右不超出。容許一個裝置像素的邊緣反鋸齒。
        const edge = 1 / _pixelRatio;
        final reason = '圖形 $still、轉圈 $ring';
        expect(
          still.top - ring.top,
          inInclusiveRange(-edge, 1),
          reason: reason,
        );
        expect(
          ring.bottom - still.bottom,
          inInclusiveRange(-edge, 1),
          reason: reason,
        );
        expect(
          still.left - ring.left,
          greaterThanOrEqualTo(-edge),
          reason: reason,
        );
        expect(
          ring.right - still.right,
          greaterThanOrEqualTo(-edge),
          reason: reason,
        );
        expect(
          tester.getSize(find.byType(LoadingSpinner)),
          Size.square(box),
          reason: '靜止圖示佔的外框和轉圈一樣',
        );
      });
    }
  });

  group('骨架', () {
    // 換成共用元件前，呼叫處是「SizedBox 包轉圈」或沒給大小的轉圈。
    for (final size in <double?>[null, 12, 16, 18, 22]) {
      testWidgets('和原本的寫法算出一樣的骨架（大小 $size）', (tester) async {
        await tester.pumpWidget(_app(const SizedBox()));
        final context = tester.element(find.byType(Scaffold));
        const before = CircularProgressIndicator(strokeWidth: 2);
        final old = groupedPartShape(
          size == null
              ? before
              : SizedBox.square(dimension: size, child: before),
          context,
        );
        final now = groupedPartShape(
          LoadingSpinner(size: size, strokeWidth: 2),
          context,
        );
        expect(now.height, old.height);
        expect(now.width, old.width);
        expect(
          [for (final m in now.marks) (m.rect, m.radius)],
          [for (final m in old.marks) (m.rect, m.radius)],
        );
        expect(now.marks, isNotEmpty);
      });
    }
  });

  group('守門', () {
    test('小轉圈用共用元件，移除動畫時才會靜止', () {
      final violations = <String>[];
      final found = <String>{};
      for (final file
          in Directory('lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart'))) {
        final path = file.path.replaceAll(r'\', '/').substring('lib/'.length);
        if (path == _component) continue;
        final lines = indeterminateSpinnerLines(file.readAsStringSync());
        if (lines.isEmpty) continue;
        found.add(path);
        if (_exceptions.containsKey(path)) continue;
        for (final line in lines) {
          violations.add('lib/$path:$line');
        }
      }
      final stale = [
        for (final path in _exceptions.keys)
          if (!found.contains(path)) path,
      ];
      expect(stale, isEmpty, reason: '例外清單上的檔案已經沒有直接建的轉圈，從清單刪掉：$stale');
      expect(
        violations,
        isEmpty,
        reason:
            '小轉圈用共用元件（lib/$_component），移除動畫時才會靜止；'
            '直接建不定進度的 CircularProgressIndicator 的地方：\n'
            '${violations.join('\n')}',
      );
    });

    test('抓得到直接建的轉圈，不誤抓樣式比對、註解與定進度的', () {
      expect(
        indeterminateSpinnerLines('''
// CircularProgressIndicator() 在註解裡
final a = CircularProgressIndicator(strokeWidth: 2);
final b = const CircularProgressIndicator();
final c = CircularProgressIndicator.adaptive(
  strokeWidth: 2,
);
final d = CircularProgressIndicator(value: 0.4);
final e = CircularProgressIndicator(
  color: f(g(1)),
  value: progress,
);
switch (w) { case CircularProgressIndicator(): break; }
if (w is CircularProgressIndicator) {}
'''),
        [2, 3, 4],
      );
    });
  });
}

const _canvas = 64.0;
const _pixelRatio = 8.0;

/// [child] 置中畫在 [_canvas] 見方的白底上，深色筆畫的可見範圍（邏輯像素，
/// 相對畫布左上角）。
Future<Rect> _inkBounds(
  WidgetTester tester,
  Widget child, {
  bool disableAnimations = false,
}) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    _app(
      RepaintBoundary(
        key: key,
        child: ColoredBox(
          color: Colors.white,
          child: SizedBox.square(
            dimension: _canvas,
            child: Center(child: child),
          ),
        ),
      ),
      disableAnimations: disableAnimations,
    ),
  );
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final pixels = (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: _pixelRatio);
    return image.toByteData(format: ui.ImageByteFormat.rawRgba);
  }))!;
  final width = (_canvas * _pixelRatio).round();
  var left = width;
  var top = width;
  var right = 0;
  var bottom = 0;
  for (var y = 0; y < width; y++) {
    for (var x = 0; x < width; x++) {
      if (pixels.getUint8((y * width + x) * 4) < 128) {
        if (x < left) left = x;
        if (x + 1 > right) right = x + 1;
        if (y < top) top = y;
        if (y + 1 > bottom) bottom = y + 1;
      }
    }
  }
  return Rect.fromLTRB(
    left / _pixelRatio,
    top / _pixelRatio,
    right / _pixelRatio,
    bottom / _pixelRatio,
  );
}

/// 共用元件本身（相對 `lib/`）。
const _component = 'shared/widgets/loading_spinner.dart';

/// 可以直接建轉圈的檔案（相對 `lib/`）→ 原因。清單上的檔案已經沒有直接建的
/// 轉圈時，測試會要求刪掉那一項。
const _exceptions = <String, String>{
  'features/audiobook/audiobook_page.dart': '播放鍵裡的轉圈另外定（等使用者看圖選）',
};

final _construction = RegExp(
  r'(?<![\w.])(case\s+)?CircularProgressIndicator(?:\.adaptive)?\s*\(',
);

/// [source] 裡直接建不定進度（沒給 `value:`）的轉圈所在的行號；樣式比對
/// （`case CircularProgressIndicator()`）與註解不算。
List<int> indeterminateSpinnerLines(String source) {
  final code = source.replaceAllMapped(
    RegExp(r'//[^\n]*'),
    (m) => ' ' * m.group(0)!.length,
  );
  final lines = <int>[];
  for (final match in _construction.allMatches(code)) {
    if (match.group(1) != null) continue;
    var depth = 1;
    var end = match.end;
    while (end < code.length && depth > 0) {
      final char = code[end++];
      if (char == '(') depth++;
      if (char == ')') depth--;
    }
    final arguments = code.substring(match.end, end);
    if (RegExp(r'(?<!\w)value\s*:').hasMatch(arguments)) continue;
    lines.add('\n'.allMatches(code.substring(0, match.start)).length + 1);
  }
  return lines;
}
