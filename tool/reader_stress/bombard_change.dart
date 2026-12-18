// 慣性中更換內容或排版。逐幀記錄紙是否已蓋住，以及紙下的舊正文是否仍在原位。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/theme/app_style.dart';

import '../../test/support/reader_interaction.dart';
import 'sampling.dart';

ReaderLayoutSpec stressLayout(Size size, ReaderStylePreferences style) =>
    ReaderLayoutSpec.fromViewport(
      viewportSize: size,
      style: ReaderLayoutStyle(
        fontSize: style.fontSize,
        lineHeight: style.lineHeight,
        letterSpacing: style.letterSpacing,
        paragraphSpacing: style.paragraphSpacing,
        paddingTop: style.paddingTop,
        paddingBottom: style.paddingBottom,
        paddingLeft: style.paddingLeft,
        paddingRight: style.paddingRight,
        titleFontSize: style.titleFontSize,
        textIndent: style.textIndent,
      ),
    );

Future<void> present(
  WidgetTester tester,
  ReaderInteractionHarness reader,
  ReaderStylePreferences style, {
  required bool kraft,
  required Duration duration,
}) async {
  final book = reader.runtime;
  final colors = AppStyle.kraft.light;
  await tester.pumpWidget(
    MaterialApp(
      home: ReaderRuntimeOwner(
        runtime: book,
        child: ReaderTextView(
          runtime: book,
          backgroundColor: kraft ? colors.readerBackground : Colors.white,
          textColor: kraft ? colors.readerText : Colors.black,
          style: style,
          viewportController: reader.viewport,
          enableDiskCache: false,
          preprocessor: const TextPreprocessor(useIsolate: false),
        ),
      ),
    ),
    duration: duration,
  );
}

void changeTests(Directory out) {
  for (final name in ['jump', 'font', 'style', 'resize']) {
    testWidgets(name, (tester) async {
      final scale = stressScale;
      final reader = ReaderInteractionHarness(scale: scale);
      final book = stressBook(start: 3);
      savedReaderProgress = null;
      await reader.pumpReader(tester, customRuntime: book);
      await reader.settle(tester);
      final frames = <Map<String, Object?>>[];
      final directory = Directory('${out.path}/$name')..createSync();
      var tick = 0;
      late Simulation physics;
      late Duration release;
      var first = false;
      final kraft = name == 'style';
      Duration next() {
        tick++;
        return tickTime(tick) - tickTime(tick - 1);
      }

      Future<void> save(String phase, {bool image = false}) async {
        final veil = tester
            .widgetList<LoadingVeil>(find.byType(LoadingVeil))
            .firstOrNull
            ?.controller;
        final scrolled = find
            .byType(ReaderPixelAlignment)
            .evaluate()
            .isNotEmpty;
        final p = scrolled ? reader.scrollPosition(tester) : null;
        // 切色取第一拍，換代取開始掀紙的第一拍。後面另拍同位置停穩的圖。
        if (!first &&
            phase == 'during' &&
            (kraft || (veil?.isRevealing ?? false)) &&
            scrolled) {
          first = true;
          phase = 'first';
          image = true;
        }
        final seconds = (tickTime(tick) - release).inMicroseconds / 1000000;
        if (image) {
          final root = tester.renderObject<RenderReaderPixelAlignment>(
            find.byType(ReaderPixelAlignment),
          );
          File('${directory.path}/$phase.png')
              .writeAsBytesSync(await readerPixels(tester, root, scale));
        }
        final at = book.state.visibleLocation;
        frames.add({
          'tick': tick,
          'scale': scale,
          'height': book.state.layoutSpec.viewportSize.height,
          'color': tester
              .widget<ReaderTextView>(find.byType(ReaderTextView))
              .textColor
              .toARGB32(),
          'phase': phase,
          'location': [at.chapterIndex, at.charOffset, at.visualOffsetPx],
          'cover': veil == null || !veil.isVisible
              ? 'none'
              : veil.isCovered
              ? 'covered'
              : veil.isRevealing
              ? 'reveal'
              : 'fade',
          'generation': book.state.layoutGeneration,
          'font': book.state.layoutSpec.style.fontSize,
          'width': book.state.layoutSpec.viewportSize.width,
          'position': p?.pixels,
          if (kraft) 'target': physics.x(seconds),
          if (kraft) 'done': physics.isDone(seconds),
          'scrolling': p?.isScrollingNotifier.value,
          if (p != null) 'extent': [p.minScrollExtent, p.maxScrollExtent],
          'blocks': visibleBlocks(tester, scale),
        });
      }

      var finger = touch(tester, fraction: .95);
      final tracker = VelocityTracker.withKind(ui.PointerDeviceKind.touch)
        ..addPosition(Duration.zero, finger);
      final drag = await tester.startGesture(finger);
      for (var dy = 11.0; dy <= 55; dy += 4) {
        finger -= Offset(0, dy);
        checkFinger(tester, finger);
        tracker.addPosition(tickTime(tick + 1), finger);
        await drag.moveTo(finger, timeStamp: tickTime(tick + 1));
        await tester.pump(next());
      }
      release = tickTime(tick + 1);
      physics = const ReaderScrollPhysics().createBallisticSimulation(
        reader.scrollPosition(tester).copyWith(),
        -tracker.getVelocity().pixelsPerSecond.dy,
      )!;
      await drag.up(timeStamp: release);
      for (var i = 0; i < 9; i++) {
        await tester.pump(next());
      }
      expect(reader.scrollPosition(tester).isScrollingNotifier.value, isTrue);
      await save('before', image: true);
      final size = name == 'resize' ? const Size(320, 544) : readerTestSize;
      final style = name == 'font'
          ? readerTestStyle.copyWith(fontSize: 24)
          : readerTestStyle;
      Future<void>? changed;
      if (name == 'jump') {
        changed = book.jumpToChapter(11);
        await tester.pump(next());
      } else {
        if (!kraft) {
          changed = book.applyPresentation(spec: stressLayout(size, style));
        }
        if (name == 'resize') tester.view.physicalSize = size * scale;
        await present(tester, reader, style, kraft: kraft, duration: next());
      }
      for (var n = 0; n < 600; n++) {
        await save('during');
        if (!tester.binding.hasScheduledFrame &&
            book.state.hasStableWorld &&
            frames.last['cover'] == 'none' &&
            frames.last['scrolling'] == false) {
          break;
        }
        await tester.pump(next());
      }
      expect(first, isTrue);
      expect(frames.last['cover'], 'none');
      expect(frames.last['scrolling'], isFalse);
      expect(
        book.state.hasStableWorld && !tester.binding.hasScheduledFrame,
        isTrue,
      );
      await changed;
      await save('end', image: true);
      await tester.pumpAndSettle(tickTime(1));
      await save('still', image: true);
      if (kraft) {
        final target =
            frames.firstWhere((r) => r['phase'] == 'first')['position']
                as double;
        reader.scrollPosition(tester).jumpTo(target);
        await tester.pumpAndSettle(tickTime(1));
        await save('reference', image: true);
      }
      File('${directory.path}/change.json')
          .writeAsStringSync(jsonEncode(frames));
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
