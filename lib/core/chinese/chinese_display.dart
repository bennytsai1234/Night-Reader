import 'package:flutter/widgets.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/chinese/chinese_text_converter.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 書籍資訊的顯示時繁簡轉換：書名、作者、簡介、分類與章節標題。
///
/// 繁簡轉換只改「顯示」，不改資料：資料庫、書源回傳的書與閱讀紀錄一律
/// 保留原文，否則換源與進度對應都會失準。搜尋另外處理：關鍵字原文之外
/// 也送另一種寫法，比對時繁簡視為相同（`normalizeSearchText`），與這裡的
/// 顯示模式無關。
///
/// 轉換模式與閱讀設定的「繁簡轉換」為同一個值
/// （0：不轉換、1：簡轉繁、2：繁轉簡），由 ReaderSettingsController
/// 在載入與變更時同步；App 啟動時由 [start] 讀出。
abstract final class ChineseDisplay {
  /// 沒設定過時的模式：簡轉繁（維護者自己讀書用的設定，2026-11-06）。
  static const int defaultMode = 1;

  static final ChineseDisplayMode mode = ChineseDisplayMode();
  static const ChineseTextConverter _converter = ChineseTextConverter();

  /// 字典這一輪載入失敗：顯示原文，不再等它。
  static bool _dictionaryFailed = false;

  /// App 啟動、建第一幀之前呼叫一次：照閱讀設定定下轉換模式，並在背景
  /// 載入字典。載入完成前轉換會原樣返回，所以要轉換時，書架這類第一次
  /// 顯示書名的畫面先看 [readyOf] 再換成內容，書名不會在畫面上從原文
  /// 一下子變成轉換後的字。
  static Future<void> start(SharedPreferences prefs) =>
      _loading = _start(prefs);

  /// [start] 做完時完成：讀字典檔、送進背景 isolate 解析、要轉換（書的
  /// 資訊照閱讀偏好轉，或介面是簡體）時讓顯示轉換後文字的地方重建一次，
  /// 都在主執行緒上有工作。開 App 的進場等它做完才開始長骨架
  /// （`LaunchEntrance.prepared`）。沒呼叫 [start]（測試）時已完成：每次
  /// 給一個新的，不留一個建好的 future 給之後的呼叫端（future 在建立它的
  /// zone 裡通知等的人，測試一個接一個換 zone）。
  static Future<void> get loaded => _loading ?? Future<void>.value();
  static Future<void>? _loading;

  static Future<void> _start(SharedPreferences prefs) async {
    mode.value = prefs.getInt(PreferKey.readerChineseConvert) ?? defaultMode;
    try {
      await ChineseUtils.initialize();
    } catch (e, stack) {
      AppLog.e('ChineseUtils load error: $e', error: e, stackTrace: stack);
      _dictionaryFailed = true;
    }
    // 書的資訊不轉換、介面也是繁體時，已顯示的文字不受字典影響，不必重建。
    if (mode.value != 0 ||
        languagePrefIsSimplified(prefs.getString(PreferKey.language))) {
      mode.refresh();
    }
  }

  /// 目前的模式下，書籍資訊能不能照轉換後的樣子顯示：不轉換、字典已載入，
  /// 或字典載入失敗（顯示原文）。登記字典載入完成時重建。
  static bool readyOf(BuildContext context) {
    ChineseDisplayLook.of(context);
    return mode.value == 0 || ChineseUtils.isInitialized || _dictionaryFailed;
  }

  static String convert(String text, {int? convertType}) {
    final type = convertType ?? mode.value;
    if (text.isEmpty || type == 0) return text;
    // 字典還沒載入時原樣返回，這時的結果不記。
    if (!ChineseUtils.isInitialized || text.length > _cacheMaxLength) {
      return _converter.convert(text, convertType: type);
    }
    final cache = _cache.putIfAbsent(type, () => <String, String>{});
    final cached = cache.remove(text);
    if (cached != null) return cache[text] = cached;
    final converted = _converter.convert(text, convertType: type);
    cache[text] = converted;
    if (cache.length > _cacheMaxEntries) cache.remove(cache.keys.first);
    return converted;
  }

  /// 書名、作者、簡介這類顯示文字在每次重建時都會再轉一次（搜尋結果串流
  /// 進來時一秒重建好幾次），所以記下最近轉過的。依轉換方向分開，各留
  /// 最近用到的 [_cacheMaxEntries] 筆；超過 [_cacheMaxLength] 字的（例如
  /// 整段簡介以外的長文）不記。上限約幾 MB。
  static final Map<int, Map<String, String>> _cache = {};
  static const int _cacheMaxEntries = 2000;
  static const int _cacheMaxLength = 512;
}

final class ChineseDisplayMode extends ValueNotifier<int> {
  ChineseDisplayMode() : super(0);

  void refresh() => notifyListeners();
}

/// 讓畫面在轉換模式變更時自動重建；掛在 MaterialApp.builder 之下，
/// 所有頁面都在其範圍內。
class ChineseDisplayScope extends StatefulWidget {
  const ChineseDisplayScope({super.key, required this.child});

  final Widget child;

  @override
  State<ChineseDisplayScope> createState() => _ChineseDisplayScopeState();
}

class _ChineseDisplayScopeState extends State<ChineseDisplayScope> {
  Object _look = Object();

  void _changed() => setState(() => _look = Object());

  @override
  void initState() {
    super.initState();
    ChineseDisplay.mode.addListener(_changed);
  }

  @override
  void dispose() {
    ChineseDisplay.mode.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ChineseDisplayLook(look: _look, child: widget.child);
}

/// 底下的書籍資訊照哪一次的繁簡顯示：[look] 換了就重建。看不見的頁面在自己
/// 外面再放一層、留著舊的，之後才補換（`ThemeWhenShown`）。
class ChineseDisplayLook extends InheritedWidget {
  const ChineseDisplayLook({
    super.key,
    required this.look,
    required super.child,
  });

  final Object look;

  /// 現在的 [look]，並登記換了時重建；沒有掛 [ChineseDisplayScope] 時是 null。
  static Object? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChineseDisplayLook>()?.look;

  @override
  bool updateShouldNotify(ChineseDisplayLook oldWidget) =>
      look != oldWidget.look;
}

extension ChineseDisplayContext on BuildContext {
  /// 以目前的繁簡轉換模式顯示書籍資訊文字，並登記模式變更時重建。
  String zh(String text) {
    ChineseDisplayLook.of(this);
    return ChineseDisplay.convert(text);
  }
}
