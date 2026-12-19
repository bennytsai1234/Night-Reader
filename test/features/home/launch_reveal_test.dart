import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/main.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:provider/provider.dart';

import '../../shared/widgets/skeleton/paint_samples.dart';
import '../../support/app_harness.dart';
import '../../support/screenshot.dart';

import 'package:night_reader/shared/theme/app_tokens.dart';

const _width = 393.0;
const _height = 852.0;
const _frame = Duration(milliseconds: 16);

typedef _Shot = ({
  List<int>? columns,
  _Load load,
  bool entered,
  List<double> depths,
  List<Rect> layout,
  bool covered,
});

/// 會讓手機多開一張離屏畫布、或重新取樣底下畫面的圖層。
class _Load {
  const _Load({
    required this.opacity,
    required this.masks,
    required this.fullScreenMasks,
    required this.blurs,
    required this.blurStrengths,
  });

  final int opacity;
  final int masks;
  final int fullScreenMasks;
  final int blurs;
  final int blurStrengths;

  bool fitsIn(_Load rest) =>
      opacity <= rest.opacity &&
      masks <= rest.masks &&
      fullScreenMasks <= rest.fullScreenMasks &&
      blurs <= rest.blurs &&
      blurStrengths <= rest.blurStrengths;

  @override
  String toString() =>
      '半透明圖層 $opacity、遮罩 $masks（整個畫面 $fullScreenMasks）、'
      '背景模糊 $blurs（$blurStrengths 種強度）';
}

_Load _loadOf(Layer root) {
  var opacity = 0, masks = 0, fullScreen = 0, blurs = 0;
  final strengths = <String>{};
  void visit(Layer? layer) {
    for (; layer != null; layer = layer.nextSibling) {
      if (layer is OpacityLayer && (layer.alpha ?? 255) < 255) opacity++;
      if (layer is ShaderMaskLayer) {
        masks++;
        final rect = layer.maskRect;
        if (rect != null &&
            rect.width >= _width * 0.9 &&
            rect.height >= _height * 0.5) {
          fullScreen++;
        }
      }
      if (layer is BackdropFilterLayer && layer.filter != null) {
        blurs++;
        strengths.add(layer.filter.toString());
      }
      if (layer is ContainerLayer) visit(layer.firstChild);
    }
  }

  visit(root);
  return _Load(
    opacity: opacity,
    masks: masks,
    fullScreenMasks: fullScreen,
    blurs: blurs,
    blurStrengths: strengths.length,
  );
}

/// 一段換場的格數（0.6 秒，一格 16ms）。
final int _span =
    (AppMotion.skeletonReveal.inMicroseconds / _frame.inMicroseconds).ceil();

/// 骨架離開元件樹後多錄幾格：骨架層留到換場播完才拿掉（ADR 0035），之後
/// 再錄 idle 的格數，確定換場後的畫面不再變。
final int _idleFrames =
    (AppMotion.stillGap.inMicroseconds / _frame.inMicroseconds).ceil();

/// 第 [k] 格（換場從第 [start] 格開始）每一行像素的理想濃度。
List<double> _alphas(int width, int k, int start) {
  final progress =
      ((k - start) *
              _frame.inMicroseconds /
              AppMotion.skeletonReveal.inMicroseconds)
          .clamp(0.0, 1.0);
  return [
    for (var x = 0; x < width; x++)
      SkeletonReveal.incomingOpacityAt(progress, (x + 0.5) / width),
  ];
}

void main() {
  for (final mode in ['light', 'dark']) {
    testWidgets('the launch reveal crossfades the whole screen left to right '
        'with no extra layers ($mode)', (tester) async {
      tester.view
        ..physicalSize = const Size(_width, _height)
        ..devicePixelRatio = 1
        ..padding = const FakeViewPadding(top: 32, bottom: 24)
        ..viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);
      setUpScreenshot(
        tester,
        size: const Size(_width, _height),
        devicePixelRatio: 1,
      );

      final covers = coverDirectory();
      await tester.runAsync(() async {
        await setUpApp(prefs: {'themeMode': mode});
        await seedLibrary(withContent: false);
        await seedCovers(covers);
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: AppProviders.providers,
          child: const NightReaderApp(),
        ),
      );

      final shots = <_Shot>[];
      LaunchEntranceMotion? entrance;
      var sawSkeleton = false;
      var entered = false;
      var tail = -1;
      for (var i = 0; i < 600 && tail < _span + _idleFrames + 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(_frame);
        final view = tester.binding.renderViews.first;
        final layer = view.debugLayer! as OffsetLayer;
        final columns = sweepColumns(tester);
        final skeleton = find.byType(SkeletonBox).evaluate().isNotEmpty;
        sawSkeleton |= skeleton;
        final shelfPage = find.byType(BookshelfPage).evaluate();
        if (shelfPage.isNotEmpty) {
          entrance ??= LaunchEntrance.maybeOf(shelfPage.first);
        }
        entered |= entrance?.skeleton.isCompleted ?? false;
        final depths = <double>[];
        if (entered && skeleton) {
          for (final e in find.byType(SkeletonBox).evaluate()) {
            final phase = Skeleton.phaseOf(e);
            if (phase != null) {
              for (final u in [0.18, 0.5, 0.82]) {
                depths.add(phase.depthAt(u, SkeletonLook.of(e).breath));
              }
              break;
            }
          }
        }
        final layout = <Rect>[
          for (final e in find.byType(RichText).evaluate())
            if (e.findRenderObject() case final RenderBox box when box.hasSize)
              box.localToGlobal(Offset.zero) & box.size,
        ];
        shots.add((
          columns: columns,
          load: _loadOf(layer),
          entered: entered,
          depths: depths,
          layout: layout,
          covered: tester
              .widgetList<AppTransitionSwitch>(find.byType(AppTransitionSwitch))
              .any(
                (w) =>
                    w.held &&
                    w.outgoing is RawImage &&
                    (w.outgoing as RawImage).image != null,
              ),
        ));
        if (tail >= 0) {
          tail++;
        } else if (sawSkeleton && !skeleton) {
          tail = 0;
        }
      }
      // 先收掉 App，淺色比對失敗也不會讓下一輪卡在前一輪的背景工作。
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester, const Duration(seconds: 3));
      await tester.pump(const Duration(minutes: 1));

      expect(
        tail,
        greaterThanOrEqualTo(_span + _idleFrames + 12),
        reason: '換場要播完',
      );

      final start =
          shots.indexWhere((s) => s.columns?.any((a) => a > 0) ?? false) - 1;
      expect(start, greaterThanOrEqualTo(2));
      expect(shots[start].entered, isTrue);
      expect(shots[start].columns, everyElement(0));
      final resting = shots
          .take(start + 1)
          .where((s) => s.depths.isNotEmpty)
          .toList();
      expect(resting.length, greaterThanOrEqualTo(2));
      for (final frame in resting.reversed.take(2)) {
        expect(frame.depths, everyElement(closeTo(1, 1 / 255)));
      }
      for (var k = start + 1; k < start + _span; k++) {
        final columns = shots[k].columns!;
        expect(columns, hasLength(_width.toInt()));
        final ideal = _alphas(columns.length, k, start);
        for (var x = 0; x < columns.length; x++) {
          expect(
            columns[x],
            closeTo(ideal[x] * 255, 2),
            reason: 'frame $k column $x',
          );
        }
      }
      // 定格圖仍覆蓋整頁時，底下的元件尚未顯示。從換回內容的第一格起比。
      final live = shots
          .skip(start + _span)
          .skipWhile((s) => s.columns != null)
          // 預建分頁時，書架快照蓋著底下借用一幀的分頁。
          .where((s) => !s.covered)
          .take(5)
          .toList();
      expect(live, hasLength(5));
      expect(live.first.layout, isNotEmpty);
      for (final shot in live) {
        expect(shot.columns, isNull);
        expect(shot.layout, live.first.layout);
      }
      // 換場每一格的合成負擔不比換完之後靜止的畫面多。
      final rest = shots[start + _span + 4].load;
      final heavier = [
        for (var k = start + 1; k < start + _span; k++)
          if (!shots[k].load.fitsIn(rest))
            '換場第 ${k - start} 格：${shots[k].load}',
      ];
      expect(heavier, isEmpty);
    });
  }
}
