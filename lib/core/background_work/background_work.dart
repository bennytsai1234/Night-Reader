import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/get_it.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 按了暫停、還沒停好時的通知內文與頁面上那一列。
const String backgroundWorkPausing = '正在暫停…';

/// 按了結束、還沒停好時的通知內文與頁面上那一列。
const String backgroundWorkEnding = '正在結束…';

/// 通知欄上一件背景工作的樣子：標題是工作，內文是做到哪裡；[progress]
/// 是整件的進度（0 到 1），null 是不畫進度條（ADR 0058）。
@immutable
class BackgroundWorkStatus {
  const BackgroundWorkStatus({
    required this.title,
    required this.text,
    this.progress,
    this.pausable = false,
    this.settling = false,
  });

  /// 做到一半按了暫停或結束時的樣子：內文寫正在暫停或結束，不放按鈕。
  const BackgroundWorkStatus.settling(
    this.title, {
    required bool pausing,
    this.progress,
  }) : text = pausing ? backgroundWorkPausing : backgroundWorkEnding,
       pausable = false,
       settling = true;

  final String title;
  final String text;
  final double? progress;

  /// 通知放「暫停」：這件工作暫停後能接著做。
  final bool pausable;

  /// 正在暫停或結束：通知不放按鈕。
  final bool settling;

  /// 通知上的按鈕，照順序（`BackgroundWorkService.kt` 認這幾個名字）。
  List<String> get actions => settling
      ? const []
      : pausable
      ? const ['pause', 'end']
      : const ['end'];

  /// 交給系統的進度：千分之幾。進度條畫不出比這更細的差別，同一個千分位
  /// 不重送。
  int? get permille => progress == null
      ? null
      : (progress!.clamp(0.0, 1.0) * BackgroundWork.progressMax).round();

  @override
  bool operator ==(Object other) =>
      other is BackgroundWorkStatus &&
      other.title == title &&
      other.text == text &&
      other.permille == permille &&
      other.pausable == pausable &&
      other.settling == settling;

  @override
  int get hashCode => Object.hash(title, text, permille, pausable, settling);
}

/// 一件使用者按了才開始的長工作：修復異常書源、單一書源的 AI 修復、
/// 校驗書源、AI 找書（ADR 0058）、放到背景的搜尋（ADR 0070）。
abstract interface class BackgroundJob {
  /// 通知上按了「暫停」、從最近使用滑掉夜讀，或系統的時間到了：停下、做到
  /// 的留著，之後按繼續接著做。
  void pauseFromSystem();

  /// 通知上按了「結束」：工作就此結束，結果留著。
  void endFromSystem();

  /// 點了通知：回到這件工作的頁面。
  void openFromNotification();
}

/// 交給 Android 的那一半：前景服務與通知（`BackgroundWorkService.kt`）。
abstract interface class BackgroundWorkPlatform {
  /// 顯示或更新通知；第一次會啟動前景服務。傳回系統肯不肯開。
  Future<bool> show(BackgroundWorkStatus status);

  /// 收掉通知、停掉前景服務。
  Future<void> hide();

  /// 通知上的暫停（`pause`）、結束（`end`）、開啟（`open`），或滑掉夜讀、
  /// 系統時限到（`terminate`，連同排隊的工作一起停）。
  set onAction(void Function(String action)? handler);
}

/// 背景工作：一次只跑一件；跑的時候前景服務讓系統別凍結夜讀、關螢幕時
/// 照跑，通知欄顯示進度，不跳出、不出聲（ADR 0058）。
///
/// 工作本身照舊在主 isolate 跑；這裡只管位置與通知。
class BackgroundWork extends ChangeNotifier with WidgetsBindingObserver {
  BackgroundWork({BackgroundWorkPlatform? platform, this._requestPermission})
    : _platform = platform ?? _defaultPlatform() {
    _platform?.onAction = _handleAction;
  }

  static final BackgroundWork instance = BackgroundWork(
    requestPermission: () => AppPermissionService().requestNotification(),
  );

  /// 通知上只有數字在變時，兩次更新至少隔多久。Android 一秒收太多次更新會
  /// 直接丟掉後面的，連「正在暫停…」也可能不見；校驗與背景搜尋一秒可以做完
  /// 好幾個書源，每個都送也只是讓系統一直重畫通知欄。
  static const Duration progressInterval = Duration(seconds: 1);

  /// 進度條的總格數，和 `BackgroundWorkService.kt` 一致。
  static const int progressMax = 1000;

  /// 只有 Android 有前景服務；iOS 不讓 App 在背景跑這種工作，測試在電腦上跑。
  static BackgroundWorkPlatform? _defaultPlatform() =>
      !kIsWeb && Platform.isAndroid ? _MethodChannelPlatform() : null;

  final BackgroundWorkPlatform? _platform;

  /// 第一次開始工作時要通知權限（原本只在第一次朗讀時要）。
  Future<void> Function()? _requestPermission;

  BackgroundJob? _job;

  /// 滑掉夜讀或系統時限到後，直到回前景才接受新的工作。按 Home 不會進入這個狀態。
  bool get terminated => _terminated;
  bool _terminated = false;

  /// [_job] 只是佔著位置、還沒開始（[reserve]）：不送通知、通知上的按鈕不轉給
  /// 它，等它 [begin]。
  bool _reserved = false;

  /// 現在要顯示的樣子，與最後真的送給系統的樣子。
  BackgroundWorkStatus? _shown;
  BackgroundWorkStatus? _sent;

  /// 送給系統的順序：前一個送完才送下一個，收掉之後不會被晚到的更新叫回來。
  Future<void> _sending = Future<void>.value();
  int _notification = 0;

  /// 剛更新過通知、還沒過 [progressInterval]；這段時間變的進度記在 [_held]，
  /// 時間到只送最後的樣子。
  Timer? _quiet;
  bool _held = false;

  /// 系統拒絕或送不過去的錯誤：連續相同的只記一次。
  String? _lastError;

  /// 有一件在跑：其他幾件的開始與繼續是灰的。
  bool get isBusy => _job != null;

  /// 開 App 時收掉上次留下的通知與前景服務：程序還在、Flutter 引擎卻重開過
  /// 時（Activity 被收掉後播放套件拆了引擎），舊的通知沒有人會收（ADR 0058）。
  /// 這時還沒有工作在跑才收。
  void clearLeftover() {
    if (_job != null) return;
    _send(() async {
      if (_job == null && _sent == null) await _platform!.hide();
    });
  }

  BackgroundJob? get current => _job;

  /// 使用者按下去、頁面推入動畫還沒播完（ADR 0018）：先佔住位置，別件開不了、
  /// 自動換源排在後面，但不送通知、不要權限，等 [begin] 才開始。已經有一件
  /// 佔著時傳回 false。佔了之後一定要 [begin] 或 [end]。
  bool reserve(BackgroundJob job) {
    if (_terminated || _job != null) return false;
    _job = job;
    _reserved = true;
    _shown = null;
    notifyListeners();
    return true;
  }

  /// 開始 [job]（[reserve] 佔住的那件也從這裡開始）：已經有別件佔著時不開始，
  /// 傳回 false。要在 App 看得到時呼叫（使用者剛按下去、或推入動畫剛播完）：
  /// Android 不讓背景的 App 啟動前景服務。
  bool begin(BackgroundJob job, BackgroundWorkStatus status) {
    if (_terminated) return false;
    if (_job != null && !identical(_job, job)) return false;
    if (identical(_job, job) && !_reserved) return _shown != null;
    _job = job;
    _reserved = false;
    _shown = status;
    _show(job, askPermission: true);
    notifyListeners();
    return true;
  }

  /// 排在現在那一件後面的工作：只有自動換源排隊（ADR 0069 是 0058「不做
  /// 排隊」的例外）。
  ({BackgroundJob job, BackgroundWorkStatus status, Completer<bool> started})?
  _queued;

  /// 開始 [job]；有別件在跑時排在它後面，它結束時接著開始。輪到時傳回 true，
  /// 系統已要求全部停下就傳回 false。自動換源是靜默的，不在刪書源時要通知權限。
  ///
  /// 接著開始時通知不收、直接換成 [job] 的樣子：前景服務一直開著，夜讀那時
  /// 不在前景也接得上（Android 不讓背景的 App 啟動前景服務）。
  Future<bool> beginAfterCurrent(
    BackgroundJob job,
    BackgroundWorkStatus status,
  ) {
    if (_terminated) return Future.value(false);
    if (identical(_job, job)) return Future.value(_shown != null);
    final queued = _queued;
    if (queued != null) {
      assert(identical(queued.job, job), 'only one job waits');
      return queued.started.future;
    }
    if (_job == null) {
      _job = job;
      _shown = status;
      _show(job);
      notifyListeners();
      return Future.value(true);
    }
    final started = Completer<bool>();
    _queued = (job: job, status: status, started: started);
    return started.future;
  }

  /// [job] 做到哪裡了：內容和上一次一樣（同一個千分位）時不送。只有內文與
  /// 進度變時照 [progressInterval] 送最後的樣子；標題或按鈕變了、正在暫停
  /// 又按了結束，馬上送。
  void update(BackgroundJob job, BackgroundWorkStatus status) {
    if (!identical(_job, job) || _shown == null || status == _shown) return;
    _shown = status;
    final sent = _sent;
    if (_quiet != null &&
        sent != null &&
        sent.title == status.title &&
        listEquals(sent.actions, status.actions) &&
        (!status.settling || sent.text == status.text)) {
      _held = true;
      return;
    }
    _show(job);
  }

  void _startQuiet() {
    _quiet?.cancel();
    _held = false;
    _quiet = Timer(progressInterval, () {
      _quiet = null;
      final job = _job;
      if (_held && job != null) _show(job);
      _held = false;
    });
  }

  void _stopQuiet() {
    _quiet?.cancel();
    _quiet = null;
    _held = false;
  }

  /// [job] 結束了（做完、停下、出錯，或佔著還沒開始就不做了）：收掉通知，
  /// 位置空出來；有排隊的（[beginAfterCurrent]）就換成它，通知不收。
  void end(BackgroundJob job) {
    if (!identical(_job, job)) return;
    _reserved = false;
    final queued = _queued;
    if (queued != null) {
      _queued = null;
      _job = queued.job;
      _shown = queued.status;
      _show(queued.job);
      queued.started.complete(true);
      notifyListeners();
      return;
    }
    _job = null;
    // 只佔著位置的沒送過通知，系統收掉的也不再收第二次。
    if (_shown != null) _hide();
    _shown = null;
    notifyListeners();
  }

  void _hide() {
    _stopQuiet();
    _notification++;
    _send(() async {
      _sent = null;
      await _platform!.hide();
    });
  }

  /// 自動換源每輪都是同一個物件。收掉後即使它馬上又開始，舊通知也不能
  /// 趕在 hide 之前送出新一輪的進度。
  void _show(BackgroundJob job, {bool askPermission = false}) {
    final notification = _notification;
    _send(() async {
      if (notification != _notification) return;
      final request = askPermission ? _requestPermission : null;
      if (request != null) {
        _requestPermission = null;
        try {
          await request();
        } catch (error) {
          _log('notification permission', error);
        }
        if (notification != _notification) return;
      }
      final shown = _shown;
      if (!identical(_job, job) || shown == null || shown == _sent) return;
      final first = _sent == null;
      _sent = shown;
      _startQuiet();
      final started = await _platform!.show(shown);
      if (first && !started) {
        _log('show', 'the system did not start the service');
      }
    });
  }

  void _send(Future<void> Function() action) {
    if (_platform == null) return;
    _sending = _sending.then((_) async {
      try {
        await action();
      } catch (error) {
        _log('channel', error);
      }
    });
  }

  void _handleAction(String action) {
    if (action == 'terminate') {
      _terminate();
      return;
    }
    final job = _job;
    // 還沒送或已經收掉通知，晚到的按鈕都不再轉交。
    if (job == null || _shown == null) return;
    switch (action) {
      case 'pause':
        job.pauseFromSystem();
      case 'end':
        job.endFromSystem();
      case 'open':
        job.openFromNotification();
    }
  }

  void _terminate() {
    if (_terminated) return;
    _terminated = true;
    WidgetsBinding.instance.addObserver(this);
    // 先撤回排隊的工作，再請當件暫停；它可能當場呼叫 end 交出位置。
    final queued = _queued;
    _queued = null;
    queued?.started.complete(false);
    // 原生端已收掉服務。丟掉停好前晚到的更新，讓下一次能重新申請。
    _shown = null;
    _hide();
    if (_reserved) {
      _job = null;
      _reserved = false;
    } else {
      _job?.pauseFromSystem();
    }
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    WidgetsBinding.instance.removeObserver(this);
    _terminated = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopQuiet();
    if (_terminated) WidgetsBinding.instance.removeObserver(this);
    _platform?.onAction = null;
    super.dispose();
  }

  void _log(String what, Object error) {
    final text = '$what: $error';
    if (text == _lastError) return;
    _lastError = text;
    AppLog.e('BackgroundWork: $text', error: error);
  }
}

class _MethodChannelPlatform implements BackgroundWorkPlatform {
  static const MethodChannel _channel = MethodChannel(
    'night_reader/background_work',
  );

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    // 通知照介面語言整段轉換，內文裡的書源名稱也一起轉；按鈕的字也由這裡
    // 給（ADR 0066）。
    final simplified = languagePrefIsSimplified(
      getIt<SharedPreferences>().getString(PreferKey.language),
    );
    String ui(String text) =>
        simplified ? UiLanguageText.toSimplified(text) : text;
    return await _channel.invokeMethod<bool>('show', {
          'title': ui(status.title),
          'text': ui(status.text),
          'progress': status.permille ?? -1,
          'actions': status.actions,
          'actionLabels': {'pause': ui('暫停'), 'end': ui('結束')},
        }) ??
        false;
  }

  @override
  Future<void> hide() => _channel.invokeMethod<void>('hide');

  @override
  set onAction(void Function(String action)? handler) {
    _channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async {
              handler(call.method);
              return null;
            },
    );
  }
}
