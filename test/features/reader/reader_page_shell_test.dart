import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:night_reader/features/reader/features/menu/reader_failure_layer.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/screen/reader_battery_glyph.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/glass_motion.dart';

/// 跑 [action] 期間每種元件重建了幾次。
Future<Map<Type, int>> countRebuilds(Future<void> Function() action) async {
  final rebuilds = <Type, int>{};
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    previous?.call(element, builtOnce);
    final type = element.widget.runtimeType;
    rebuilds[type] = (rebuilds[type] ?? 0) + 1;
  };
  try {
    await action();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return rebuilds;
}

void main() {
  late int showControls;
  late int dismissControls;
  late int systemBacks;
  late int exitIntents;
  late int timedTtsTaps;
  late int stopTtsCalls;
  late ReaderSidePanelController panel;

  const contentKey = Key('reader-content');

  Future<ScrollController> pumpShell(
    WidgetTester tester, {
    bool controlsVisible = false,
    ValueListenable<bool>? controls,
    ValueListenable<ReaderLifecycle?>? lifecycle,
    ValueListenable<bool> menusReady = const AlwaysStoppedAnimation(true),
    ValueListenable<ReaderInfoState>? infoStates,
    ValueListenable<int>? chapters,
    ReaderInfoSlots headerInfo = const ReaderInfoSlots(
      left: ReaderInfoItem.none,
      right: ReaderInfoItem.none,
    ),
    Widget? brightnessControl,
    SleepTimer? sleepTimer,
    double paddingHorizontal = 12,
    double menuInset = AppGrouped.margin,
    double? topCutoutExtent = 40,
    bool hideStatusBar = true,
    VoidCallback? onDrawerClosed,
    VoidCallback? onMenuHidden,
    ReaderInfoTarget? loadingTarget,
    String? fontFamily,
    ReaderTtsPhase ttsPhase = ReaderTtsPhase.idle,
    List<String> titles = const ['第一章', '第二章', '第三章'],
    Listenable? titleChanges,
    ReaderClockFormat clockFormat = ReaderClockFormat.hour24,
  }) async {
    showControls = 0;
    timedTtsTaps = 0;
    stopTtsCalls = 0;
    dismissControls = 0;
    systemBacks = 0;
    exitIntents = 0;
    panel = ReaderSidePanelController();
    addTearDown(panel.dispose);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final menu = ReaderMenuController();
    addTearDown(menu.dispose);
    final fixed = ValueNotifier(controlsVisible);
    addTearDown(fixed.dispose);
    final visibility = controls ?? fixed;
    final firstChapter = ValueNotifier(0);
    addTearDown(firstChapter.dispose);
    final chapter = chapters ?? firstChapter;
    void noop() {}
    void noopPercent(double _) {}
    ReaderInfoSnapshot snapshot() => ReaderInfoSnapshot(
      state: infoStates?.value ?? ReaderInfoState.ready,
      target: loadingTarget,
      fontFamily: fontFamily,
      clockFormat: clockFormat,
      progressFractionDigits: 1,
    );
    final info = ValueNotifier<ReaderInfoSnapshot>(snapshot());
    addTearDown(info.dispose);
    if (infoStates != null) {
      infoStates.addListener(() => info.value = snapshot());
    }
    final status = ValueNotifier<ReaderMenuStatus>(
      ReaderMenuStatus(ttsPhase: ttsPhase, sleepTimer: sleepTimer),
    );
    addTearDown(status.dispose);
    final inset = ValueNotifier<double>(menuInset);
    addTearDown(inset.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderPageShell(
          book: Book(
            bookUrl: 'http://shell.test',
            name: '殼層測試書',
            author: '作者',
            origin: 'local',
            originName: '本地',
          ),
          content: ListView.builder(
            key: contentKey,
            controller: scroll,
            itemCount: 200,
            itemBuilder: (_, index) =>
                SizedBox(height: 40, child: Text('第 $index 行')),
          ),
          chapterPanelController: panel,
          chapterPanel: ReaderChaptersDrawer(
            chapters: const [],
            currentChapter: chapter,
            titleFor: (_) => '',
            onChapterTap: (_) {},
            shown: panel.shown,
          ),
          onChapterPanelClosed: onDrawerClosed,
          backgroundColor: Colors.white,
          infoColor: Colors.black,
          textColor: Colors.black,
          controlsVisible: visibility,
          lifecycle: lifecycle ?? ValueNotifier(ReaderLifecycle.ready),
          failure: (_) => const ReaderUnavailableMessage(message: '取不到正文'),
          menusReady: menusReady,
          info: info,
          originName: '本地',
          navigation: ReaderChapterNavigationState(
            chapterCount: 3,
            current: chapter,
            scrub: menu.scrub,
            titleFor: (index) => titles[index],
            titles: titleChanges,
          ),
          menuStatus: status,
          hideStatusBar: hideStatusBar,
          topCutoutExtent: topCutoutExtent,
          headerInfo: headerInfo,
          footerInfo: const ReaderInfoSlots(
            left: ReaderInfoItem.bookName,
            right: ReaderInfoItem.none,
          ),
          paddingHorizontal: paddingHorizontal,
          menuInset: inset,
          paddingTop: 0,
          paddingBottom: 0,
          footerOffset: 4,
          edgeFade: 14,
          dayNightIcon: Icons.dark_mode_rounded,
          dayNightTooltip: '切換深色模式',
          onExitIntent: () => exitIntents += 1,
          onSystemBack: () => systemBacks += 1,
          onAddBookmark: noop,
          onOpenDrawer: noop,
          onTts: noop,
          onTimedTts: () => timedTtsTaps += 1,
          onStopTts: () => stopTtsCalls += 1,
          onInterface: noop,
          onAdvanced: noop,
          onAutoPage: noop,
          onToggleDayNight: noop,
          onReplaceRule: noop,
          onShowControls: () => showControls += 1,
          onDismissControls: () => dismissControls += 1,
          onPrevChapter: noop,
          onNextChapter: noop,
          onScrubStart: noopPercent,
          onScrubbing: noopPercent,
          onScrubEnd: noopPercent,
          brightnessControl: brightnessControl,
          onMenuHidden: onMenuHidden,
        ),
      ),
    );
    return scroll;
  }

  testWidgets('開書失敗：左上角的返回直接離開；選單開著時由選單的返回接手', (tester) async {
    final controls = ValueNotifier(false);
    addTearDown(controls.dispose);
    final lifecycle = ValueNotifier(ReaderLifecycle.cold);
    addTearDown(lifecycle.dispose);
    await pumpShell(tester, controls: controls, lifecycle: lifecycle);
    expect(find.byTooltip('返回').hitTestable(), findsNothing);

    lifecycle.value = ReaderLifecycle.unavailable;
    await tester.pumpAndSettle();
    expect(find.text('取不到正文'), findsOneWidget);
    final at = tester.getRect(find.byTooltip('返回').hitTestable());
    // 原因的中心在頁首下緣（含淡出）到底部之間，和其他頁同一個比例。
    final state = find.byType(AppStateView);
    final top = at.bottom + AppGlass.headerFadeHeight;
    final bottom = tester.getRect(find.byType(ReaderFailureLayer)).bottom;
    expect(
      tester
          .getRect(
            find.descendant(of: state, matching: find.byType(Column)).first,
          )
          .center
          .dy,
      closeTo(top + (bottom - top) * AppStateView.centerAt, 0.5),
    );
    await tester.tap(find.byTooltip('返回').hitTestable());
    expect(exitIntents, 1);
    expect(systemBacks, 0);

    // 空白處點一下照樣叫出選單。
    await tester.tapAt(const Offset(400, 500));
    expect(showControls, 1);
    controls.value = true;
    await tester.pumpAndSettle();
    final back = find.byTooltip('返回').hitTestable();
    expect(back, findsOneWidget);
    expect(tester.getRect(back), at, reason: '兩顆在同一個位置，換手時不跳');
    expect(
      find.ancestor(of: back, matching: find.byType(ReaderTopMenu)),
      findsOneWidget,
    );
    // 原因與動作也讓位：矮的畫面上才不會被選單壓住一半。
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.text('取不到正文'),
              matching: find.descendant(
                of: find.byType(ReaderFailureLayer),
                matching: find.byType(AnimatedOpacity),
              ),
            ),
          )
          .opacity,
      0,
    );
  });

  testWidgets('同一章重載後換了章名，選單上的章名跟著換', (tester) async {
    // 改標題規則或繁簡轉換時同一章重載，章號沒變、顯示章名變了。
    final titles = ['第一章', '第二章', '第三章'];
    final titleChanges = ValueNotifier(0);
    addTearDown(titleChanges.dispose);
    await pumpShell(
      tester,
      controlsVisible: true,
      titles: titles,
      titleChanges: titleChanges,
    );
    await tester.pumpAndSettle();
    expect(find.text('第一章'), findsWidgets);

    titles[0] = '第一章　雨夜';
    titleChanges.value++;
    await tester.pump();
    expect(find.text('第一章　雨夜'), findsWidgets);
    expect(find.text('第一章'), findsNothing);
  });

  testWidgets('the info rows use the same side margin as the body text', (
    tester,
  ) async {
    for (final padding in const [12.0, 24.0]) {
      await pumpShell(
        tester,
        controlsVisible: false,
        paddingHorizontal: padding,
      );
      // 頁尾左欄是書名，從左邊距起排（選單收著時上方選單的書名另有一份）。
      final footerName = find.byWidgetPredicate(
        (w) => w is Text && w.data == '殼層測試書' && w.textAlign == TextAlign.left,
      );
      expect(tester.getTopLeft(footerName).dx, padding);
    }
  });

  testWidgets('the contents count as closed only once fully closed', (
    tester,
  ) async {
    var closed = 0;
    await pumpShell(
      tester,
      controlsVisible: false,
      onDrawerClosed: () => closed += 1,
    );

    // 準備面板那一幀很重時再停 0.1 秒才滑（pumpAndSettle 不等計時器）。
    panel.open();
    await tester.pump();
    await tester.pump(AppMotion.stillGap);
    await tester.pumpAndSettle();

    // 收起動畫一開始就算「收起」的通知不算數：要收到底才完成。
    panel.close();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(closed, 0);

    await tester.pumpAndSettle();
    expect(closed, 1);
  });

  testWidgets('the menus slide in and out instead of popping', (tester) async {
    final controls = ValueNotifier(false);
    addTearDown(controls.dispose);
    await pumpShell(tester, controls: controls);

    /// 選單離停好的位置還差多少（以自身大小為單位）。
    double awayOf(Type menu) => tester
        .widget<FractionalTranslation>(
          find
              .descendant(
                of: find.byType(menu),
                matching: find.byType(FractionalTranslation),
              )
              .first,
        )
        .translation
        .distance;

    // 選單不能被重建成終點狀態、直接跳到位。
    controls.value = true;
    await tester.pump();
    await tester.pump(AppMotion.readerMenuIn ~/ 2);
    expect(awayOf(ReaderTopMenu), inExclusiveRange(0, 1));
    expect(awayOf(ReaderBottomMenu), inExclusiveRange(0, 1));
    // 只滑不淡：玻璃上方沒有半透明圖層，模糊不會到最後一幀才糊上。
    expectNoGlassUnderFade(tester);
    await tester.pumpAndSettle();
    expect(awayOf(ReaderTopMenu), 0);
    expect(awayOf(ReaderBottomMenu), 0);

    controls.value = false;
    await tester.pump();
    await tester.pump(AppMotion.readerMenuOut ~/ 2);
    expect(awayOf(ReaderTopMenu), inExclusiveRange(0, 1));
    expect(awayOf(ReaderBottomMenu), inExclusiveRange(0, 1));
    expectNoGlassUnderFade(tester);
    await tester.pumpAndSettle();
    expect(awayOf(ReaderBottomMenu), 1);
  });

  testWidgets('opening and closing the menus only moves them; buttons, titles, '
      'the progress bar and the info rows are not rebuilt', (tester) async {
    final controls = ValueNotifier(false);
    addTearDown(controls.dispose);
    await pumpShell(
      tester,
      controls: controls,
      brightnessControl: const SizedBox.expand(),
    );
    await tester.pumpAndSettle();

    final rebuilds = await countRebuilds(() async {
      for (final shown in [true, false]) {
        controls.value = shown;
        await tester.pump();
        await tester.pump(AppMotion.readerMenuOut ~/ 2);
        expectNoGlassUnderFade(tester);
        await tester.pumpAndSettle();
      }
    });

    expect(rebuilds[GlassSlide] ?? 0, greaterThan(0), reason: '選單要真的滑動');
    for (final type in [
      ReaderPageShell,
      ReaderTopMenu,
      ReaderBottomMenu,
      GlassIconButton,
      TextButton,
      Slider,
      Text,
      Icon,
    ]) {
      expect(rebuilds[type] ?? 0, 0, reason: '選單開關不應重建 $type');
    }
  });

  testWidgets('the icon-only battery draws the battery without a number', (
    tester,
  ) async {
    await pumpShell(
      tester,
      headerInfo: const ReaderInfoSlots(
        left: ReaderInfoItem.batteryIcon,
        right: ReaderInfoItem.battery,
      ),
    );
    await tester.pumpAndSettle();
    // 頁首左欄只有電池，右欄的「電量」照舊是數字。
    expect(find.byType(ReaderBatteryGlyph), findsOneWidget);
    expect(find.textContaining('%'), findsOneWidget);
  });

  group('時間的寫法', () {
    final hour24 = find.textContaining(RegExp(r'^\d\d:\d\d$'));

    Future<String> shownTime(
      WidgetTester tester, {
      required ReaderClockFormat format,
      required bool phone24Hour,
    }) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = phone24Hour;
      addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
      await pumpShell(
        tester,
        clockFormat: format,
        headerInfo: const ReaderInfoSlots(
          left: ReaderInfoItem.time,
          right: ReaderInfoItem.none,
        ),
      );
      await tester.pumpAndSettle();
      return tester
          .widget<Text>(find.textContaining(RegExp(r'^\d{1,2}:\d\d$')))
          .data!;
    }

    bool matches(String shown, String pattern) {
      final now = DateTime.now();
      // 分鐘剛好跳過時，畫面上可能還是前一分鐘。
      return [
        now,
        now.subtract(const Duration(minutes: 1)),
      ].any((time) => DateFormat(pattern).format(time) == shown);
    }

    testWidgets('跟隨手機；固定 24 或 12 小時制時不看手機', (tester) async {
      for (final (format, phone24Hour, pattern) in [
        (ReaderClockFormat.phone, true, 'HH:mm'),
        (ReaderClockFormat.phone, false, 'h:mm'),
        (ReaderClockFormat.hour24, false, 'HH:mm'),
        (ReaderClockFormat.hour12, true, 'h:mm'),
      ]) {
        final shown = await shownTime(
          tester,
          format: format,
          phone24Hour: phone24Hour,
        );
        expect(matches(shown, pattern), isTrue, reason: '$format $shown');
      }
    });

    testWidgets('手機改了寫法，回到 App 就跟著變', (tester) async {
      await shownTime(
        tester,
        format: ReaderClockFormat.phone,
        phone24Hour: true,
      );
      expect(hour24, findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      final shown = tester
          .widget<Text>(find.textContaining(RegExp(r'^\d{1,2}:\d\d$')))
          .data!;
      expect(matches(shown, 'h:mm'), isTrue, reason: shown);
    });

    testWidgets('時鐘被整頁蓋住或離開 App 時不排更新，回來只排一次', (tester) async {
      final timers = <Timer>[];
      final active = timers.where((timer) => timer.isActive);
      await runZoned(
        () async {
          await shownTime(
            tester,
            format: ReaderClockFormat.phone,
            phone24Hour: true,
          );
          expect(active, hasLength(1));
          final navigator = tester.state<NavigatorState>(
            find.byType(Navigator),
          );
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
          await tester.pumpAndSettle();
          expect(active, isEmpty, reason: '閱讀頁已被蓋住');
          navigator.pop();
          await tester.pumpAndSettle();
          expect(active, hasLength(1));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          expect(active, isEmpty, reason: 'App 已離開前景');
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(active, hasLength(1));
          await tester.pumpWidget(const SizedBox.shrink());
          expect(active, isEmpty);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration > Duration.zero &&
                duration <= const Duration(minutes: 1)) {
              timers.add(timer);
            }
            return timer;
          },
        ),
      );
    });
  });

  testWidgets('the screen reader hears the latest battery level without the '
      'row rebuilding', (tester) async {
    final semantics = tester.ensureSemantics();
    MockStreamHandlerEventSink? sink;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const EventChannel('night_reader/battery'),
          MockStreamHandler.inline(
            onListen: (arguments, events) {
              sink = events;
            },
          ),
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            const EventChannel('night_reader/battery'),
            null,
          ),
    );
    await pumpShell(
      tester,
      headerInfo: const ReaderInfoSlots(
        left: ReaderInfoItem.batteryIcon,
        right: ReaderInfoItem.time,
      ),
    );
    await tester.pumpAndSettle();

    // 第一個 pump 送達電量（重建排到下一幀），第二個畫出來。
    Future<void> report(int percent, {bool charging = false}) async {
      sink!.success({'percent': percent, 'charging': charging});
      await tester.pump();
      await tester.pump();
    }

    await report(80);
    // 電量與時間合成頁首這一列的一句。
    expect(find.bySemanticsLabel(RegExp(r'^電量 80%\n時間 \d')), findsOneWidget);

    await report(30, charging: true);
    expect(find.bySemanticsLabel(RegExp(r'^電量 30%')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('電量 80%')), findsNothing);
    semantics.dispose();
  });

  testWidgets('系統重報一樣的電量時畫面不重畫，數字或充電變了才畫', (tester) async {
    late MockStreamHandlerEventSink sink;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = EventChannel('night_reader/battery');
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    await pumpShell(
      tester,
      headerInfo: const ReaderInfoSlots(
        left: ReaderInfoItem.none,
        right: ReaderInfoItem.battery,
      ),
    );
    await tester.pumpAndSettle();

    // 回報之後需不需要多畫一幀。
    Future<bool> redraws(int percent, {bool charging = false}) async {
      sink.success({'percent': percent, 'charging': charging});
      await tester.idle();
      final scheduled = tester.binding.hasScheduledFrame;
      await tester.pump();
      return scheduled;
    }

    await redraws(80);
    expect(find.text('80%'), findsOneWidget);
    expect(await redraws(80), isFalse);
    expect(await redraws(79), isTrue);
    expect(find.text('79%'), findsOneWidget);
    expect(await redraws(79, charging: true), isTrue);
    expect(await redraws(79, charging: true), isFalse);
  });

  testWidgets('a chapter change updates the chapter titles and the prev/next '
      'buttons without rebuilding the frame or the menus', (tester) async {
    final chapter = ValueNotifier(0);
    addTearDown(chapter.dispose);
    await pumpShell(
      tester,
      controlsVisible: true,
      chapters: chapter,
      headerInfo: const ReaderInfoSlots(
        left: ReaderInfoItem.chapterTitle,
        right: ReaderInfoItem.none,
      ),
    );
    await tester.pumpAndSettle();
    TextButton button(String label) => tester.widget<TextButton>(
      find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
    );
    // 上方選單與頁首各一份。
    expect(find.text('第一章'), findsNWidgets(2));
    expect(button('上一章').onPressed, isNull);

    final rebuilds = await countRebuilds(() async {
      chapter.value = 1;
      await tester.pump();
    });

    expect(find.text('第一章'), findsNothing);
    expect(find.text('第二章'), findsNWidgets(2));
    expect(button('上一章').onPressed, isNotNull);
    expect(button('下一章').onPressed, isNotNull);
    for (final type in [
      ReaderPageShell,
      ReaderTopMenu,
      ReaderBottomMenu,
      GlassIconButton,
    ]) {
      expect(rebuilds[type] ?? 0, 0, reason: '換章不應重建 $type');
    }
  });

  testWidgets('a tap on the header or footer with the menu open only closes '
      'it', (tester) async {
    await pumpShell(tester, controlsVisible: true);
    final size = tester.getSize(find.byType(ReaderPageShell));

    // 頁尾最底下兩點，在下方選單底下的留白裡。
    await tester.tapAt(Offset(size.width / 2, size.height - 2));
    await tester.pumpAndSettle();

    expect(dismissControls, 1);
    expect(showControls, 0);
  });

  testWidgets('the page hears when the menus are fully off screen', (
    tester,
  ) async {
    final controls = ValueNotifier(true);
    addTearDown(controls.dispose);
    var hidden = 0;
    await pumpShell(
      tester,
      controls: controls,
      brightnessControl: const SizedBox.expand(),
      onMenuHidden: () => hidden += 1,
    );
    await tester.pumpAndSettle();
    expect(hidden, 0);

    // 收起一開始不算：要等選單滑出畫面，頁面才推下一頁或開始重工作。
    controls.value = false;
    await tester.pump();
    await tester.pump(AppMotion.readerMenuOut ~/ 2);
    expect(hidden, 0);
    await tester.pump(AppMotion.readerMenuOut);
    expect(hidden, 1);

    controls.value = true;
    await tester.pumpAndSettle();
    expect(hidden, 1);
  });

  testWidgets('選單還沒建時叫出又在同一幀收起：照樣通知選單已不在畫面上', (tester) async {
    final controls = ValueNotifier(false);
    addTearDown(controls.dispose);
    var hidden = 0;
    await pumpShell(
      tester,
      controls: controls,
      menusReady: const AlwaysStoppedAnimation(false),
      onMenuHidden: () => hidden += 1,
    );
    expect(find.byType(ReaderBottomMenu), findsNothing);

    // 當下建的選單等下一幀才打開；打開前又收起，選單沒滑進來，也就沒有
    // 收起動畫播完的那一下。
    controls.value = true;
    controls.value = false;
    await tester.pump();
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    expect(hidden, 1);
  });

  testWidgets('等畫面停下才建的選單一格只建一塊，先建好的不跟著重建', (tester) async {
    final ready = ValueNotifier(false);
    addTearDown(ready.dispose);
    const bar = Key('brightness');
    await pumpShell(
      tester,
      menusReady: ready,
      brightnessControl: const SizedBox.expand(key: bar),
    );
    int built(Type type) =>
        find.byType(type, skipOffstage: false).evaluate().length;
    List<int> pieces() => [
      built(ReaderTopMenu),
      built(ReaderBottomMenu),
      find.byTooltip('替換規則', skipOffstage: false).evaluate().length,
      find.byKey(bar, skipOffstage: false).evaluate().length,
    ];
    expect(pieces(), [0, 0, 0, 0]);

    final rebuilds = <Type, int>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      final type = element.widget.runtimeType;
      rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
    ready.value = true;
    try {
      await tester.pump();
      expect(pieces(), [1, 0, 0, 0]);
      await tester.pump();
      expect(pieces(), [1, 1, 0, 0]);
      await tester.pump();
      expect(pieces(), [1, 1, 1, 0]);
      await tester.pump();
      expect(pieces(), [1, 1, 1, 1]);
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(rebuilds[ReaderTopMenu], 1);
    expect(rebuilds[ReaderBottomMenu], 1);
  });

  testWidgets('選單一塊一塊建到一半就叫出：其餘當下建好，照常滑入', (tester) async {
    final ready = ValueNotifier(false);
    final controls = ValueNotifier(false);
    addTearDown(ready.dispose);
    addTearDown(controls.dispose);
    await pumpShell(tester, controls: controls, menusReady: ready);
    ready.value = true;
    await tester.pump();
    expect(find.byType(ReaderBottomMenu), findsNothing);
    controls.value = true;
    await tester.pump();
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('目錄').hitTestable(), findsOneWidget);
  });

  testWidgets('header and footer open the menu only on a finished tap', (
    tester,
  ) async {
    await pumpShell(tester, controlsVisible: false);
    final size = tester.getSize(find.byType(ReaderPageShell));
    final header = Offset(size.width / 2, 20);
    final footer = Offset(size.width / 2, size.height - 10);

    await tester.dragFrom(header, const Offset(0, 120));
    await tester.dragFrom(footer, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(showControls, 0);

    await tester.tapAt(header);
    await tester.tapAt(footer);
    expect(showControls, 2);
  });

  testWidgets('swiping the text with the menu open closes it and scrolls', (
    tester,
  ) async {
    final scroll = await pumpShell(tester, controlsVisible: true);
    final center = tester.getCenter(find.byKey(contentKey));

    await tester.dragFrom(center, const Offset(0, -150));
    await tester.pumpAndSettle();

    expect(dismissControls, 1);
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets('a tap on the text with the menu open only closes it', (
    tester,
  ) async {
    await pumpShell(tester, controlsVisible: true);

    await tester.tapAt(tester.getCenter(find.byKey(contentKey)));
    await tester.pumpAndSettle();

    expect(dismissControls, 1);
    expect(showControls, 0);
  });

  const timeAndBattery = ReaderInfoSlots(
    left: ReaderInfoItem.time,
    right: ReaderInfoItem.battery,
  );
  for (final (size, ratio, systemTop, cutout) in const [
    (Size(1260, 2800), 3.85, 154.0, 104.0),
    (Size(1170, 2532), 3.0, 150.0, 135.0),
    (Size(1080, 2340), 2.625, 63.0, 0.0),
    (Size(828, 1792), 2.0, 88.0, null),
  ]) {
    testWidgets('隱藏狀態列時選單與頁首重疊一個實體像素（密度 $ratio、挖孔高 $cutout）', (tester) async {
      tester.view.devicePixelRatio = ratio;
      tester.view.physicalSize = size;
      tester.view.padding = FakeViewPadding(top: systemTop);
      addTearDown(tester.view.reset);

      await pumpShell(
        tester,
        controlsVisible: true,
        topCutoutExtent: cutout == null ? null : cutout / ratio,
        headerInfo: timeAndBattery,
      );
      await tester.pumpAndSettle();

      // 正文上邊距為零，正文頂就是實際頁首底。
      final headerBottom = tester.getTopLeft(find.byKey(contentKey)).dy;
      final title = find.ancestor(
        of: find.text('殼層測試書'),
        matching: find.byType(GlassSurface),
      );
      for (final item in [
        find.byTooltip('返回'),
        title,
        find.byTooltip('加入書籤'),
      ]) {
        final top = tester.getTopLeft(item).dy;
        expect((headerBottom - top) * ratio, closeTo(1, 0.001));
      }
    });
  }

  testWidgets('顯示系統狀態列或關閉頁首資訊時，選單保留系統頂端間距', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 80);
    addTearDown(tester.view.reset);
    for (final hideStatusBar in [false, true]) {
      await pumpShell(
        tester,
        controlsVisible: true,
        hideStatusBar: hideStatusBar,
        topCutoutExtent: 28,
        headerInfo: hideStatusBar
            ? const ReaderInfoSlots(
                left: ReaderInfoItem.none,
                right: ReaderInfoItem.none,
              )
            : timeAndBattery,
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byTooltip('返回')).dy, 40 + AppSpacing.xs);
    }
  });

  testWidgets('the brightness bar fills the gap between the menus, centred', (
    tester,
  ) async {
    const barKey = Key('brightness');
    await pumpShell(
      tester,
      controlsVisible: true,
      brightnessControl: const SizedBox.expand(key: barKey),
    );
    await tester.pumpAndSettle();

    final bar = tester.getRect(find.byKey(barKey));
    final top = tester.getRect(find.byType(ReaderTopMenu));
    final bottom = tester.getRect(find.byType(ReaderBottomMenu));
    expect(bar.top - top.bottom, AppSpacing.xl);
    expect(bottom.top - bar.bottom, AppSpacing.xl);
    expect(bar.left, AppGrouped.margin);
  });

  for (final (inset, left) in [(8.0, 8.0), (300.0, AppGrouped.margin)]) {
    testWidgets('with the menus $inset from the edge the brightness bar sits '
        '$left from the left and starts fully off screen', (tester) async {
      const barKey = Key('brightness');
      final controls = ValueNotifier(false);
      addTearDown(controls.dispose);
      await pumpShell(
        tester,
        controls: controls,
        menuInset: inset,
        brightnessControl: const SizedBox.expand(key: barKey),
      );

      controls.value = true;
      await tester.pump();
      // 剛出發的那一幀（晚上下選單一點出發）：整條還在畫面左邊外面。
      await tester.pump(
        AppMotion.readerMenuStagger + const Duration(milliseconds: 2),
      );
      expect(tester.getRect(find.byKey(barKey)).right, lessThanOrEqualTo(0));

      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(barKey)).left, left);
    });
  }

  testWidgets('system back is handed to the page, not the exit flow', (
    tester,
  ) async {
    await pumpShell(tester, controlsVisible: false);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(systemBacks, 1);
    expect(exitIntents, 0);
  });

  testWidgets('system back with the chapter list open only closes the list', (
    tester,
  ) async {
    await pumpShell(tester, controlsVisible: false);
    panel.open();
    await tester.pump();
    await tester.pump(AppMotion.stillGap);
    await tester.pumpAndSettle();
    expect(panel.isOpen, isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(panel.isOpen, isFalse);
    expect(find.byType(Drawer), findsNothing);
    expect(find.byType(ReaderPageShell), findsOneWidget);
    expect(systemBacks, 0);
    expect(exitIntents, 0);
  });

  testWidgets('目錄開著時跳出的提示在暗幕上面，點「復原」不會把目錄關掉', (tester) async {
    await pumpShell(tester, controlsVisible: false);
    panel.open();
    await tester.pump();
    await tester.pump(AppMotion.stillGap);
    await tester.pumpAndSettle();
    expect(panel.isOpen, isTrue);

    // 左滑刪書籤的提示和閱讀器其他提示一樣，跳在閱讀頁的 Scaffold 上。
    var undone = 0;
    ScaffoldMessenger.of(tester.element(find.byType(Drawer))).showSnackBar(
      SnackBar(
        content: const Text('已刪除書籤'),
        action: SnackBarAction(label: '復原', onPressed: () => undone++),
        persist: false,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('復原'));
    await tester.pump();
    expect(undone, 1);
    expect(panel.isOpen, isTrue, reason: '點的是提示，不是暗幕');
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
  });

  testWidgets('system back while the finger is pulling the list out from the '
      'edge closes the list, not the reader', (tester) async {
    await pumpShell(tester, controlsVisible: false);
    final drag = await tester.startGesture(const Offset(5, 300));
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await drag.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(panel.isOnScreen, isTrue);

    await tester.binding.handlePopRoute();
    await drag.up();
    await tester.pumpAndSettle();

    expect(systemBacks, 0);
    expect(exitIntents, 0);
    expect(find.byType(Drawer), findsNothing);
  });

  group('timer key above the menu', () {
    late DateTime now;
    late SleepTimer timer;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      now = DateTime(2026, 10, 15, 23);
      timer = SleepTimer(onExpired: () {}, now: () => now);
    });

    tearDown(() => timer.dispose());

    Future<void> elapse(WidgetTester tester, Duration duration) async {
      now = now.add(duration);
      await tester.pump(duration);
    }

    testWidgets('shows the minutes left, rounded up', (tester) async {
      await pumpShell(tester, controlsVisible: true, sleepTimer: timer);
      expect(find.byTooltip('定時朗讀'), findsOneWidget);

      await timer.choose(SleepTimerOption.minutes15);
      timer.sync(active: true, running: true);
      await tester.pump();
      expect(find.text('15分'), findsOneWidget);

      await elapse(tester, const Duration(seconds: 59));
      expect(find.text('15分'), findsOneWidget);
      await elapse(tester, const Duration(seconds: 1));
      expect(find.text('14分'), findsOneWidget);

      await tester.tap(find.byTooltip('定時朗讀'));
      expect(timedTtsTaps, 1);
      timer.sync(active: false, running: false);
      await tester.pump();
      expect(find.text('14分'), findsNothing);
    });

    testWidgets('a tap ends the reading aloud while it reads or is paused', (
      tester,
    ) async {
      for (final phase in [ReaderTtsPhase.reading, ReaderTtsPhase.paused]) {
        await pumpShell(
          tester,
          controlsVisible: true,
          sleepTimer: timer,
          ttsPhase: phase,
        );
        expect(find.byTooltip('定時朗讀'), findsNothing, reason: '$phase');
        await tester.tap(find.byTooltip('結束朗讀'));
        expect(stopTtsCalls, 1, reason: '$phase 點一下結束朗讀');
        expect(timedTtsTaps, 0, reason: '$phase 點一下不算開始或暫停');
      }
    });

    testWidgets('a long press pauses or resumes, and does nothing while idle', (
      tester,
    ) async {
      await pumpShell(tester, controlsVisible: true, sleepTimer: timer);
      await tester.longPress(find.byTooltip('定時朗讀'));
      expect(timedTtsTaps, 0, reason: '沒在朗讀時長按不做事');
      expect(stopTtsCalls, 0);

      for (final phase in [ReaderTtsPhase.reading, ReaderTtsPhase.paused]) {
        await pumpShell(
          tester,
          controlsVisible: true,
          sleepTimer: timer,
          ttsPhase: phase,
        );
        await tester.longPress(find.byTooltip('結束朗讀'));
        expect(timedTtsTaps, 1, reason: '$phase 長按切換暫停與繼續');
        expect(stopTtsCalls, 0, reason: '$phase 長按不結束朗讀');
      }
    });

    testWidgets('a screen reader lists the long press as a custom action', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      for (final (phase, action) in const [
        (ReaderTtsPhase.reading, '暫停朗讀'),
        (ReaderTtsPhase.paused, '繼續朗讀'),
      ]) {
        await pumpShell(
          tester,
          controlsVisible: true,
          sleepTimer: timer,
          ttsPhase: phase,
        );
        final data = tester
            .getSemantics(find.bySemanticsLabel('結束朗讀'))
            .getSemanticsData();
        final labels = [
          for (final id in data.customSemanticsActionIds ?? <int>[])
            CustomSemanticsAction.getAction(id)!.label,
        ];
        expect(labels, [action], reason: '$phase');
        expect(data.label, '結束朗讀');
      }

      await pumpShell(tester, controlsVisible: true, sleepTimer: timer);
      final idle = tester
          .getSemantics(find.bySemanticsLabel('定時朗讀'))
          .getSemanticsData();
      expect(idle.customSemanticsActionIds ?? const <int>[], isEmpty);
      semantics.dispose();
    });
  });

  group('info rows while the text is loading', () {
    const headerInfo = ReaderInfoSlots(
      left: ReaderInfoItem.chapterTitle,
      right: ReaderInfoItem.bookProgress,
    );

    /// 資訊列裡的文字；頂部選單也有章名與書名，不算。
    Finder infoText(String text) => find.byElementPredicate(
      (element) =>
          element.widget is Text &&
          (element.widget as Text).data == text &&
          element.findAncestorWidgetOfExactType<ReaderTopMenu>() == null,
    );

    /// [text] 畫出來的字的中線（全域座標）：最寬的那一段字的字框中線。
    double glyphCenterOf(WidgetTester tester, Finder text) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      final length = paragraph.text.toPlainText().length;
      final widest = paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: length),
          )
          .map((box) => box.toRect())
          .reduce((a, b) => a.width >= b.width ? a : b);
      return paragraph.localToGlobal(widest.center).dy;
    }

    /// 骨架裡照 [text] 畫的那一條（字的欄位用 [SkeletonText]，不藏一份字）。
    Finder infoSkeleton(String text) => find.byWidgetPredicate(
      (widget) => widget is SkeletonText && widget.text == text,
    );

    Future<ValueNotifier<ReaderInfoState>> pumpLoading(
      WidgetTester tester,
    ) async {
      final states = ValueNotifier(ReaderInfoState.loading);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: headerInfo,
      );
      await tester.pump(AppMotion.fade);
      return states;
    }

    testWidgets('every item is a skeleton bar as wide as its text', (
      tester,
    ) async {
      final states = await pumpLoading(tester);

      // 頁首章名、全書進度，頁尾書名。
      expect(find.byType(SkeletonBox), findsNWidgets(3));
      const texts = ['第一章', '…%', '殼層測試書'];
      final bars = {
        for (final text in texts)
          text: tester.getRect(
            find.descendant(
              of: infoSkeleton(text),
              matching: find.byType(SkeletonBox),
            ),
          ),
      };

      // 換成資訊後，每一條就在那段字的位置、和字一樣寬，上下置中在畫出來
      // 的字上（不是行框：資訊列混了標點字型與退回的字型，兩者中線不同）。
      states.value = ReaderInfoState.ready;
      await tester.pumpAndSettle();
      for (final text in texts) {
        final content = tester.getRect(infoText(text));
        expect(bars[text]!.left, moreOrLessEquals(content.left), reason: text);
        expect(bars[text]!.width, content.width, reason: text);
        expect(
          bars[text]!.center.dy,
          moreOrLessEquals(glyphCenterOf(tester, infoText(text))),
          reason: text,
        );
      }
    });

    testWidgets('the battery-only bar sits on the battery, the clock bar on '
        'its digits', (tester) async {
      final states = ValueNotifier(ReaderInfoState.loading);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: const ReaderInfoSlots(
          left: ReaderInfoItem.batteryIcon,
          right: ReaderInfoItem.time,
        ),
      );
      await tester.pump(AppMotion.skeletonReveal);
      // 頁首的兩條：左邊電池、右邊時間（頁尾的書名在畫面底）。
      final header =
          [
            for (final box in find.byType(SkeletonBox).evaluate())
              tester.getRect(find.byElementPredicate((e) => identical(e, box))),
          ].where((bar) => bar.top < 100).toList()..sort(
            (a, b) => a.left.compareTo(b.left),
          );
      expect(header, hasLength(2));

      states.value = ReaderInfoState.ready;
      await tester.pumpAndSettle();
      expect(
        header.first.center.dy,
        moreOrLessEquals(
          tester.getRect(find.byType(ReaderBatteryGlyph)).center.dy,
        ),
      );
      expect(
        header.last.center.dy,
        moreOrLessEquals(glyphCenterOf(tester, find.textContaining(':'))),
      );
    });

    testWidgets('with a downloaded font the chapter title draws CJK with that '
        'font first and keeps a skeleton bar on its text', (tester) async {
      final states = ValueNotifier(ReaderInfoState.loading);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: const ReaderInfoSlots(
          left: ReaderInfoItem.chapterTitle,
          right: ReaderInfoItem.none,
        ),
        fontFamily: 'TestKai',
      );
      await tester.pump(AppMotion.fade);
      expect(infoSkeleton('第一章'), findsOneWidget);

      states.value = ReaderInfoState.ready;
      await tester.pumpAndSettle();
      final title = tester
          .widgetList<Text>(find.byType(Text))
          .firstWhere((text) => text.textSpan?.toPlainText() == '第一章');
      final spans = (title.textSpan! as TextSpan).children!.cast<TextSpan>();
      expect(spans.single.text, '第一章');
      expect(spans.single.style!.fontFamilyFallback, ['TestKai', 'sans-serif']);
    });

    testWidgets('the info fades in where its skeleton was', (tester) async {
      final states = await pumpLoading(tester);
      final skeletonTitle = tester.getRect(infoSkeleton('第一章'));

      states.value = ReaderInfoState.ready;
      await tester.pump();
      await tester.pump(AppMotion.fade ~/ 2);
      // 淡出中的骨架與淡入中的資訊同時在畫面上。
      expect(find.byType(SkeletonBox), findsNWidgets(3));
      expect(infoSkeleton('第一章'), findsOneWidget);
      expect(infoText('第一章'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.byType(SkeletonBox), findsNothing);
      expect(tester.getRect(infoText('第一章')), skeletonTitle);
    });

    testWidgets('a jump turns the info into skeleton bars in place', (
      tester,
    ) async {
      final states = ValueNotifier(ReaderInfoState.ready);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: headerInfo,
      );
      await tester.pumpAndSettle();
      expect(find.byType(SkeletonBox), findsNothing);
      final infoTitle = tester.getRect(infoText('第一章'));

      states.value = ReaderInfoState.loading;
      await tester.pump();
      // 變成骨架照骨架換場的時長。
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      // 讓開中的資訊與換進來的骨架同時在畫面上，骨架就在資訊的位置。
      expect(infoText('第一章'), findsOneWidget);
      expect(infoSkeleton('第一章'), findsOneWidget);
      expect(find.byType(SkeletonBox), findsNWidgets(3));

      await tester.pump(AppMotion.skeletonReveal);
      // 資訊淡出完就移出畫面，只剩骨架。
      expect(infoText('第一章'), findsNothing);
      expect(tester.getRect(infoSkeleton('第一章')), infoTitle);
    });

    testWidgets('the skeleton keeps breathing when the info finishes fading', (
      tester,
    ) async {
      final states = ValueNotifier(ReaderInfoState.ready);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: headerInfo,
      );
      await tester.pumpAndSettle();

      // 變成骨架照骨架換場的時長。
      states.value = ReaderInfoState.loading;
      await tester.pump();
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      final breathing = [
        for (final element in find.byType(Skeleton).evaluate())
          (element as StatefulElement).state,
      ];
      expect(breathing, hasLength(2));

      // 資訊淡完移出畫面：骨架留在原本的元素上，呼吸不從頭開始。
      await tester.pump(AppMotion.skeletonReveal);
      expect(infoText('第一章'), findsNothing);
      expect(infoSkeleton('第一章'), findsOneWidget);
      expect([
        for (final element in find.byType(Skeleton).evaluate())
          (element as StatefulElement).state,
      ], breathing);
    });

    testWidgets('switching back before the fade starts moving keeps the info', (
      tester,
    ) async {
      final states = ValueNotifier(ReaderInfoState.ready);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: headerInfo,
      );
      await tester.pumpAndSettle();

      // 兩次切換在同一個時間點：動畫已開始但濃淡還停在端點。
      states.value = ReaderInfoState.loading;
      await tester.pump();
      states.value = ReaderInfoState.ready;
      await tester.pump();
      await tester.pump(AppMotion.fade * 2);

      expect(find.byType(SkeletonBox), findsNothing);
      expect(infoText('第一章'), findsOneWidget);
      final opacity = tester.widget<SkeletonRevealLayer>(
        find
            .ancestor(
              of: infoText('第一章'),
              matching: find.byType(SkeletonRevealLayer),
            )
            .first,
      );
      expect(opacity.presence.value, 1);
    });

    testWidgets('the skeleton fades away when the text is unavailable', (
      tester,
    ) async {
      final states = await pumpLoading(tester);
      await tester.pump(AppMotion.skeletonReveal);

      states.value = ReaderInfoState.hidden;
      await tester.pump();
      await tester.pump(AppMotion.fade ~/ 2);
      // 骨架整條淡掉，不是直接拿掉。
      final fading = tester.widget<SkeletonRevealLayer>(
        find
            .ancestor(
              of: infoSkeleton('第一章'),
              matching: find.byType(SkeletonRevealLayer),
            )
            .first,
      );
      expect(fading.sweep, isFalse);
      expect(fading.presence.value, inExclusiveRange(0, 1));
      expect(find.byType(SkeletonBox), findsNWidgets(3));

      await tester.pumpAndSettle();
      expect(find.byType(SkeletonBox), findsNothing);
      expect(infoText('第一章'), findsNothing);
      expect(infoText('殼層測試書'), findsNothing);
    });

    testWidgets('the fading skeleton is drawn from the loading target', (
      tester,
    ) async {
      final states = ValueNotifier(ReaderInfoState.loading);
      addTearDown(states.dispose);
      await pumpShell(
        tester,
        controlsVisible: false,
        infoStates: states,
        headerInfo: headerInfo,
        loadingTarget: const ReaderInfoTarget(
          chapterIndex: 2,
          chapterCount: 3,
          title: '第三章　很長很長的章名',
        ),
      );
      await tester.pump(AppMotion.skeletonReveal);
      final loading = tester.getRect(infoSkeleton('第三章　很長很長的章名'));

      // 取不到正文：淡掉的仍是要開的那一章的長條，寬度不跳。
      states.value = ReaderInfoState.hidden;
      await tester.pump();
      await tester.pump(AppMotion.fade ~/ 2);
      expect(tester.getRect(infoSkeleton('第三章　很長很長的章名')), loading);
      expect(infoSkeleton('第一章'), findsNothing);
    });

    testWidgets(
      'opening in loading state shows header/footer skeleton immediately '
      'without playing a grow-in animation',
      (tester) async {
        final states = ValueNotifier(ReaderInfoState.loading);
        addTearDown(states.dispose);
        await pumpShell(
          tester,
          controlsVisible: false,
          infoStates: states,
          headerInfo: headerInfo,
        );
        final layer = tester.widget<SkeletonRevealLayer>(
          find
              .ancestor(
                of: infoSkeleton('第一章'),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        );
        expect(layer.presence.value, 1);
        expect(layer.presence.isAnimating, isFalse);
      },
    );
  });
}
