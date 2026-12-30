import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/source/source_debug_service.dart';

class SourceDebugProvider extends ChangeNotifier {
  final BookSource source;
  final String key;
  final _debugService = SourceDebugService();
  StreamSubscription<DebugLog>? _subscription;

  final List<DebugLog> _logs = [];
  List<DebugLog> get logs => List<DebugLog>.unmodifiable(_logs);
  bool get hasLogs => _logs.isNotEmpty;

  /// 複製出去的整份日誌：已知的登入值與 Cookie 遮掉，畫面上的照原樣。
  String get shareText => hideSecrets(_logs.join('\n'), _secrets);

  /// 書源存著的登入值與 Cookie、標頭裡的，和這幾輪除錯讀到或寫下的。
  final Set<String> _secrets = {};
  void Function()? _stopWatching;

  bool _isFinished = false;
  bool get isFinished => _isFinished;
  bool _isRunning = false;
  bool get isRunning => _isRunning;
  bool _isDisposed = false;

  SourceDebugProvider(this.source, this.key);

  Future<void> startDebug() async {
    if (_isDisposed || _isRunning) return;
    _isRunning = true;
    _logs.clear();
    _isFinished = false;
    notifyListeners();
    _stopWatching = watchSecrets(_secrets);
    // 這一輪沒讀到、網站卻印在網頁上的登入值也要遮，所以先收一份存著的。
    _secrets.addAll(await aiRepairSecretsOf(source));
    await _subscription?.cancel();
    if (_isDisposed) return;

    _subscription = _debugService.logStream.listen((log) {
      if (_isDisposed) return;
      _logs.add(log);
      notifyListeners();
    });

    try {
      await _debugService.startDebug(source, key);
    } catch (error) {
      if (!_isDisposed) {
        _logs.add(DebugLog(-1, '除錯失敗：$error', DateTime.now()));
        _isFinished = true;
      }
    } finally {
      _stopWatching?.call();
      if (!_isDisposed) {
        _isRunning = false;
        _isFinished = true;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _stopWatching?.call();
    unawaited(_subscription?.cancel());
    _debugService.cancel();
    super.dispose();
  }
}
