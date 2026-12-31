// 系統字級開到最大時，整個 App 的每一頁還看得完、按得到：一個情境開一個畫面，
// 換過幾種寬度與字級，各看一次 [layoutFaults]；整頁露出來的那種深色也看。
//
//   tool/flutter_test.sh test/shared/layout/large_text
//
// 要看圖或查問題時給 LARGE_TEXT_SHOTS 一個資料夾：改用真的字型，淺色、深色各
// 拍一張，問題寫進 `faults.txt` 而不讓測試失敗。LARGE_TEXT_ONLY 是逗號分隔的
// 情境名開頭，只跑那幾個；名字後面加 `=` 是只跑名字完全一樣的。LARGE_TEXT_LOOKS
// 是逗號分隔的看法名，照順序看，換掉平常那幾種（[_comparisonLooks] 也選得到）。
//
//   LARGE_TEXT_SHOTS=C:/tmp/shots LARGE_TEXT_ONLY=about \
//     tool/flutter_test.sh test/shared/layout/large_text

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';

import 'app_harness.dart';
import 'heavy.dart';
import 'layout_dump.dart';
import 'screenshot.dart';
import 'sheet_edges.dart';

/// 開出要看的畫面；開始時在書架，結束後 [checkLargeText] 收掉推上去的頁面。
typedef OpenScreen = Future<void> Function(WidgetTester tester);

/// Android 系統字級最大是 200%；平板再乘上介面自己的 1.2 倍。
const largestTextScale = 2.0;

/// 一種看法：畫面大小與系統字級。
class _Look {
  const _Look(
    this.name,
    this.size,
    this.scale, {
    this.ratio = 1,
    this.scaler,
    this.dark = false,
  });

  final String name;
  final Size size;
  final double scale;

  /// 一點幾個像素；給人看的圖要密一點。
  final double ratio;

  /// 不是直線乘上 [scale] 時的換算。
  final TextScaler? scaler;

  /// 深色也檢查。深淺只換顏色，不必每種大小都再看一次；拍圖時一律兩種都拍。
  final bool dark;
}

/// 拉長的那一種讓整頁一次露出來，不用一段一段捲。
final _looks = switch (Platform.environment['LARGE_TEXT_LOOKS']?.split(',')) {
  final names? => [
    for (final name in names)
      [..._usualLooks, ..._comparisonLooks].firstWhere((l) => l.name == name),
  ],
  null => _usualLooks,
};

/// 日常只看最容易放不下的窄手機：真的高度看固定在上下的列擠不擠得下，拉長的
/// 看整頁；其他大小、深色與一般字級在完整範圍看。
final _usualLooks = [
  const _Look('窄手機', Size(360, 640), largestTextScale),
  _Look('窄手機整頁', const Size(360, 4000), largestTextScale, dark: heavyTests),
  if (heavyTests || _shotsPath != null) ...const [
    _Look('手機', Size(412, 915), largestTextScale),
    _Look('平板', Size(800, 1280), largestTextScale),
    _Look('窄手機一般字級整頁', Size(360, 4000), 1),
  ],
  // 只拍圖：一般字級的外觀沒有變，和修改前的圖比。
  if (_shotsPath != null) _Look('窄手機一般字級', Size(360, 640), 1),
];

/// 只在點名時看：給人看的對照圖（一般手機，最大字級照真機的換算），與最窄的
/// 手機。
const _comparisonLooks = [
  _Look('寬320一般字級整頁', Size(320, 4000), 1),
  _Look('一般', Size(412, 915), 1, ratio: 2),
  _Look('最大', Size(412, 915), 2, ratio: 2, scaler: AndroidLargestTextScaler()),
];

/// Android 14 起系統字級 200% 的換算：原本就大的字放得比較少。
///
/// 對照點抄自 Android 的 `FontScaleConverterFactory`（scaleKey 2），點與點之間
/// 直線內插、最小的點以下照同一個倍數（`FontScaleConverterImpl`）。Flutter 問
/// 系統的就是這張表（`FlutterJNI.getScaledFontSize`），小數字級再拿前後兩個整數
/// 的結果內插（`PlatformDispatcher.scaleFontSize`）。
class AndroidLargestTextScaler extends TextScaler {
  const AndroidLargestTextScaler();

  static const _sp = [8, 10, 12, 14, 18, 20, 24, 30, 100];
  static const _dp = [16, 20, 24, 26, 30, 34, 36, 38, 100];

  static double _whole(int size) {
    if (size <= _sp.first) return size * _dp.first / _sp.first;
    if (size >= _sp.last) return size * _dp.last / _sp.last;
    final i = _sp.lastIndexWhere((sp) => sp <= size);
    final t = (size - _sp[i]) / (_sp[i + 1] - _sp[i]);
    return _dp[i] + (_dp[i + 1] - _dp[i]) * t;
  }

  @override
  double scale(double fontSize) {
    final low = _whole(fontSize.floor());
    final high = _whole(fontSize.ceil());
    return low + (high - low) * (fontSize - fontSize.floor());
  }

  @override
  double get textScaleFactor => 2;
}

/// 現在用的換算；null 時照系統給的直線倍數。
final _scaler = ValueNotifier<TextScaler?>(null);

Widget _withScaler(Widget app) => ValueListenableBuilder(
  valueListenable: _scaler,
  child: app,
  builder: (context, scaler, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: scaler),
    child: child!,
  ),
);

final _shotsPath = Platform.environment['LARGE_TEXT_SHOTS'];
final _only = Platform.environment['LARGE_TEXT_ONLY']?.split(',') ?? const [''];

/// 看圖時換成真的字型。檢查時用測試預設字型：每個字一樣寬，結果不隨電腦裝
/// 了哪些字型變。放在 `setUpAll`。
Future<void> loadLargeTextFonts() async {
  if (_shotsPath != null) await loadScreenshotFonts();
}

bool _wanted(String name) => _only.any(
  (only) => only.endsWith('=') ? '$name=' == only : name.startsWith(only),
);

void _show(WidgetTester tester, _Look look, [Brightness? brightness]) {
  final ratio = look.ratio;
  final padding = FakeViewPadding(top: 32 * ratio, bottom: 24 * ratio);
  _scaler.value = look.scaler;
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = look.size * ratio
    ..padding = padding
    ..viewPadding = padding;
  tester.platformDispatcher
    ..textScaleFactorTestValue = look.scale
    ..platformBrightnessTestValue = brightness ?? Brightness.light;
}

/// 依序開 [screens] 的每個畫面，把看不完、疊在一起、太小的地方一次列出來。
///
/// 整頁露出來的那種看法淺色、深色都看（[_Look.dark]）。
///
/// [reopen] 是不能留著換看法的畫面，每次關掉重開：打開時就把底下那一列照當下
/// 大小抄起來的（長按的預覽），與過幾秒自己收起的（底部提示）。
///
/// 全部在同一個測試裡：App 的單例服務第一次用到時就綁在當下測試的非同步環境。
Future<void> checkLargeText(
  WidgetTester tester,
  Map<String, OpenScreen> screens, {
  Set<String> reopen = const {},
  Map<String, Object> prefs = const {},
  Future<void> Function()? seed,
}) async {
  setUpScreenshot(tester);
  appWrapper = _withScaler;
  _show(tester, _looks.first);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  await tester.runAsync(() async {
    await setUpApp(
      prefs: {
        PreferKey.themeMode: 'system',
        // 檢查疊字要認得出實色的底；給人看的圖用預設的玻璃。
        if (!_looks.any(_comparisonLooks.contains))
          PreferKey.glassStrength: GlassStrength.solid.name,
        ...prefs,
      },
    );
    await seedLibrary();
    await seed?.call();
  });

  final found = <String, Set<String>>{};
  var at = '';
  void report(String fault) => (found[fault] ??= {}).add(at);

  // 排版放不下時框架自己會報；收起來和其他問題一起列，其他錯誤照舊讓測試失敗。
  final before = FlutterError.onError;
  FlutterError.onError = (details) {
    final message = details.exceptionAsString().split('\n').first;
    if (!message.contains('overflowed by')) {
      before?.call(details);
      return;
    }
    final source = RegExp(r'lib/[\w/]+\.dart:\d+')
        .firstMatch(details.toString().replaceAll('\\', '/'))
        ?.group(0);
    report('放不下　$message　$source');
  };
  try {
    at = '開 App';
    await pumpApp(tester);
    for (final MapEntry(key: name, value: open) in screens.entries) {
      if (!_wanted(name)) continue;
      at = '$name 打開';
      _show(tester, _looks.first);
      await settle(tester, const Duration(milliseconds: 100));
      try {
        await open(tester);
      } on StateError catch (error) {
        // 走不到這個畫面：記下來，其他畫面照看。
        report('開不起來　${error.message}');
        await _shoot(tester, '${name}_開不起來');
        await _close(tester);
        continue;
      }
      var opened = true;
      // 這個畫面本來就停在載入中：等過一次就不再等。
      var loading = false;
      for (final look in _looks) {
        for (final brightness in [
          Brightness.light,
          if (_shotsPath != null || look.dark) Brightness.dark,
        ]) {
          final dark = brightness == Brightness.dark;
          at = '$name ${look.name}${dark ? '深色' : ''}';
          if (reopen.contains(name) && !opened) {
            await _close(tester);
            _show(tester, look, brightness);
            await open(tester);
          }
          opened = false;
          _show(tester, look, brightness);
          await settle(tester, const Duration(milliseconds: 400));
          if (!loading) loading = !await _waitForContent(tester);
          if (_brightnessOf(tester) != brightness) report('深淺沒有跟著換');
          for (final fault in await layoutFaults(tester)) {
            report('${fault.problem}　${fault.what}　${fault.where}');
          }
          sheetFaults(tester).forEach(report);
          await _shoot(tester, '${name}_${look.name}_${brightness.name}');
        }
      }
      at = '$name 關上';
      await _close(tester);
    }
    at = '收掉 App';
    await tester.pumpWidget(const SizedBox.shrink());
    // 讓 App 留下的計時器跑完，測試才能正常結束。
    await tester.pump(const Duration(minutes: 1));
  } finally {
    FlutterError.onError = before;
  }

  final list = [
    for (final MapEntry(key: fault, value: where) in found.entries)
      '$fault　（${where.join('、')}）',
  ]..sort();
  if (_shotsPath case final path?) {
    File('$path/faults_${screens.keys.first}.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync(list.join('\n'));
    return;
  }
  expect(list, isEmpty, reason: '最大字級下看不完、疊在一起或按不到：\n${list.join('\n')}');
}

Future<void> _shoot(WidgetTester tester, String name) async {
  final path = _shotsPath;
  if (path != null) await saveScreenshot(tester, name, dir: Directory(path));
}

/// 整個 App 現在用的深淺。
Brightness _brightnessOf(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(Navigator).first)).brightness;

/// 回到書架：推上去的頁面與彈出層全部收掉。
Future<void> _close(WidgetTester tester) async {
  tester
      .state<NavigatorState>(find.byType(Navigator).first)
      .popUntil((route) => route.isFirst);
  await settle(tester, const Duration(milliseconds: 900));
}

/// 直接推一頁上去，不從入口一路點進來；再依序點 [then] 的字或按鈕名稱。
OpenScreen page(Widget Function() build, {List<String> then = const []}) =>
    (tester) async {
      pushRoute(tester, MaterialPageRoute<void>(builder: (_) => build()));
      await settleScreen(tester);
      for (final label in then) {
        await tapOn(tester, label);
      }
    };

/// 關掉 App 改資料再重開：App 開著時刪資料，查詢和寫入會互相等到逾時。
Future<void> reopenAppAfter(
  WidgetTester tester,
  Future<void> Function() change,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(milliseconds: 300));
  await tester.runAsync(change);
  await pumpApp(tester);
}

/// 從書架依序點 [labels]。
OpenScreen tapping(List<String> labels) => (tester) async {
  for (final label in labels) {
    await tapOn(tester, label);
  }
};

/// 在最上層的畫面上叫出彈出層：[open] 拿到的 context 在那一頁裡面。
OpenScreen popup(
  void Function(BuildContext context) open, {
  Widget Function()? on,
}) => (tester) async {
  await page(() => Scaffold(body: on?.call() ?? const SizedBox.expand()))(
    tester,
  );
  open(tester.element(find.byType(Scaffold).last));
  await settleScreen(tester);
};

void pushRoute(WidgetTester tester, Route<void> route) => unawaited(
  tester.state<NavigatorState>(find.byType(Navigator).first).push(route),
);

/// 等畫面開好：讓背景工作（資料庫、讀檔、解碼）跑完，骨架換成內容。
Future<void> settleScreen(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await settle(tester, const Duration(milliseconds: 200));
  }
  await _waitForContent(tester);
}

/// 等骨架換成內容；電腦忙時量到、拍到的才不會是骨架。等不到（畫面本來就停在
/// 載入中）回傳 false。
Future<bool> _waitForContent(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    if (find.byType(Skeleton).evaluate().isEmpty) return true;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await settle(tester, const Duration(milliseconds: 100));
  }
  return false;
}

/// 點畫面上寫著 [label]、或名稱是 [label] 的按鈕；還沒露出來就往下捲。
/// 找不到或點不到都算測試寫錯，直接失敗，不會默默看錯畫面。
Future<void> tapOn(
  WidgetTester tester,
  String label, {
  bool hold = false,
}) async {
  final target = await _reveal(tester, label);
  if (hold) {
    await tester.longPressAt(target);
  } else {
    await tester.tapAt(target);
  }
  await settleScreen(tester);
}

Future<Offset> _reveal(WidgetTester tester, String label) async {
  for (var i = 0; i < 40; i++) {
    for (final finder in [
      find.text(label),
      find.byTooltip(label),
      find.bySemanticsLabel(label),
      find.textContaining(label, findRichText: true),
    ]) {
      // 橫著捲的一列（篩選膠囊）、可以拖的長名稱，先捲到中間才點得到。
      if (finder.evaluate().firstOrNull case final element?
          when finder.hitTestable().evaluate().isEmpty &&
              Scrollable.maybeOf(element, axis: Axis.horizontal) ==
                  Scrollable.maybeOf(element)) {
        await Scrollable.maybeOf(element)?.position
            .ensureVisible(element.renderObject!, alignment: 0.5);
        await settle(tester, const Duration(milliseconds: 100));
      }
      // 最上面的畫面最後才畫：從後面找起，挑第一個真的點得到的。
      for (final element in finder.hitTestable().evaluate().toList().reversed) {
        final box = element.renderObject! as RenderBox;
        return box.localToGlobal(box.size.center(Offset.zero));
      }
    }
    // 搜尋框裡也有直向的捲動範圍，挑最大的那一個才是清單。
    final lists = find
        .byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical)
        .hitTestable()
        .evaluate()
        .map((list) => list.renderObject! as RenderBox)
        .toList();
    if (lists.isEmpty) break;
    final list = lists.reduce((a, b) => b.size.height >= a.size.height ? b : a);
    await tester.dragFrom(
      list.localToGlobal(list.size.center(Offset.zero)),
      const Offset(0, -200),
    );
    await settle(tester, const Duration(milliseconds: 100));
  }
  throw StateError(
    '畫面上找不到「$label」，看得到的字：'
    '${find.byType(RichText).hitTestable().evaluate().map((e) => (e.widget as RichText).text.toPlainText()).join('｜')}',
  );
}

/// 名字很長、分組與範圍都有填的替換規則，和一條停用的。
final sampleReplaceRules = [
  ReplaceRule(
    id: 1,
    name: '移除每一章結尾的作者閒話與活動公告',
    group: '廣告',
    pattern: r'(?m)^【(?:閒話區|作者閒話區)】[^\r\n]*$',
    scope: '夜雨聽書',
    order: 1,
  ),
  ReplaceRule(
    id: 2,
    name: '錯字',
    pattern: '夜語',
    replacement: '夜雨',
    isRegex: false,
    isEnabled: false,
    order: 2,
  ),
];
