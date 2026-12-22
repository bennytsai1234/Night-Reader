import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        ComparableExpr,
        OrderingTerm,
        TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 交給 Android 的那一半：長按桌面圖示的捷徑（`ContinueShortcut.kt`）。
abstract interface class ContinueShortcutPlatform {
  /// 只有 Android 有；iPhone 與測試用的電腦回 null。
  static ContinueShortcutPlatform? ofDevice() =>
      !kIsWeb && Platform.isAndroid ? _MethodChannelPlatform() : null;

  /// 顯示或換掉捷徑；系統暫時不收時傳回 false。
  Future<bool> show({required String label, required String bookUrl});

  /// 拿掉捷徑。釘在桌面上的拿不掉，名稱換成 [label]。
  Future<bool> hide({required String label});

  /// 使用者點了捷徑、還沒處理的那一次是哪本書（網址）；取走就清掉。
  Future<String?> takeOpened();

  /// 點了捷徑，用 [takeOpened] 取。
  set onOpened(VoidCallback? handler);
}

/// 長按夜讀圖示的捷徑「繼續：書名」，指著書架上最近看的那本。選了「離開時」
/// 要蓋住（ADR 0083）就不寫書名。
///
/// 換書、改名、移出書架、同步與還原都會動到書的資料表，所以只聽那張表；翻頁
/// 也會動到它，正在看的就是捷徑指的那本時先記著，離開那本或夜讀時才查。
class ContinueShortcut {
  ContinueShortcut({
    required this._platform,
    required this._books,
    required this._prefs,
    required this._reading,
    required this._readingUrl,
    AppLock? lock,
  }) : _lock = lock ?? AppLock.instance;

  /// 一次動作常連著寫好幾次書（整批移出、同步），等它停一下再查。
  static const Duration _settle = Duration(milliseconds: 300);

  final ContinueShortcutPlatform _platform;
  final BookDao _books;
  final SharedPreferences _prefs;

  /// 開了別本書或離開時通知；[_readingUrl] 是現在正在看的那本。
  final Listenable _reading;
  final String? Function() _readingUrl;
  final AppLock _lock;

  StreamSubscription<void>? _changes;
  AppLifecycleListener? _lifecycle;
  Timer? _timer;

  /// 書的資料表動過，還沒重查。
  bool _stale = true;
  Book? _latest;

  /// 系統收下的樣子；[bookUrl] 是 null 時沒有捷徑。
  ({String label, String? bookUrl})? _shown;

  /// 正在查或正在送；期間又有變動就再跑一次。
  bool _updating = false;
  bool _again = false;
  bool _disposed = false;

  void start() {
    _changes = _books
        .tableUpdates(TableUpdateQuery.onTable(_books.books))
        .listen((_) {
          _stale = true;
          _schedule();
        });
    _reading.addListener(_schedule);
    _lock.settingsVersion.addListener(_update);
    // 離開夜讀才看得到桌面：這時補上記著的，也跟上介面語言，並重送系統
    // 上次沒收的。
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _update());
    _update();
  }

  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    _reading.removeListener(_schedule);
    _lock.settingsVersion.removeListener(_update);
    _lifecycle?.dispose();
    _timer?.cancel();
  }

  void _schedule() {
    if (!_stale) return;
    final reading = _readingUrl();
    if (reading != null && reading == _shown?.bookUrl) return;
    _timer?.cancel();
    _timer = Timer(_settle, _update);
  }

  void _update() => unawaited(_run());

  Future<void> _run() async {
    if (_updating) {
      _again = true;
      return;
    }
    _updating = true;
    try {
      do {
        _again = false;
        if (_stale) {
          _stale = false;
          try {
            _latest = await _latestRead();
          } catch (_) {
            _stale = true;
            rethrow;
          }
        }
        if (_disposed) return;
        await _send();
      } while (_again && !_disposed);
    } catch (error, stackTrace) {
      AppLog.e('更新桌面捷徑失敗：$error', error: error, stackTrace: stackTrace);
    } finally {
      _updating = false;
    }
  }

  Future<void> _send() async {
    final book = _latest;
    final next = (label: _labelOf(book), bookUrl: book?.bookUrl);
    if (next == _shown) return;
    final accepted = book == null
        ? await _platform.hide(label: next.label)
        : await _platform.show(label: next.label, bookUrl: book.bookUrl);
    if (accepted) _shown = next;
  }

  /// 書架上最近看的那本；加入書架後沒打開過的不算。
  Future<Book?> _latestRead() =>
      (_books.select(_books.books)
            ..where(
              (t) =>
                  t.isInBookshelf.equals(true) &
                  t.durChapterTime.isBiggerThanValue(0),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.durChapterTime)])
            ..limit(1))
          .getSingleOrNull();

  /// 整句照介面語言（ADR 0066）；太長時由桌面自己截斷。
  String _labelOf(Book? book) {
    final name = book?.name.trim() ?? '';
    final label = name.isEmpty || _lock.leaveChoice != AppLeaveChoice.none
        ? '繼續閱讀'
        : '繼續：$name';
    return languagePrefIsSimplified(_prefs.getString(PreferKey.language))
        ? UiLanguageText.toSimplified(label)
        : label;
  }
}

class _MethodChannelPlatform implements ContinueShortcutPlatform {
  static const MethodChannel _channel = MethodChannel(
    'night_reader/continue_shortcut',
  );

  @override
  Future<bool> show({required String label, required String bookUrl}) async =>
      await _channel.invokeMethod<bool>('show', {
        'label': label,
        'bookUrl': bookUrl,
      }) ??
      false;

  @override
  Future<bool> hide({required String label}) async =>
      await _channel.invokeMethod<bool>('hide', {'label': label}) ?? false;

  @override
  Future<String?> takeOpened() => _channel.invokeMethod<String>('takeOpened');

  @override
  set onOpened(VoidCallback? handler) => _channel.setMethodCallHandler(
    handler == null
        ? null
        : (call) async {
            if (call.method == 'opened') handler();
            return null;
          },
  );
}
