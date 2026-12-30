import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/app_update/app_version.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 交給 Android 的那一半（`ScrollBoost.kt`）。
abstract interface class ScrollBoostPlatform {
  /// 這台手機收不收這種要求。
  Future<bool> supported();

  /// 要求維持處理器速度，過一秒沒有再要求就自己放掉。
  void hold();

  /// 立刻放掉。
  void release();
}

/// 正文捲動時請系統維持處理器速度，停下就放掉。
///
/// 手機在放手約 0.3 秒後降低處理器頻率，畫面還在滑，同樣的工作要花兩倍時間。
/// 系統收不收、收了是變快還是變慢各機型不同（照實回報耗時的做法在一台手機上
/// 反而降速，ADR 0037），所以先自己比：捲動輪流有要求和沒要求，滑行中的每一幀
/// 確實變快才留著，否則不再要求。結果記在這台手機；比的當時可能剛好過熱或
/// 開著省電，所以系統或夜讀更新後重新比。
class ScrollBoost {
  ScrollBoost({
    required this._platform,
    required this._preferences,
    required this._system,
    Duration Function()? now,
  }) : _now = now ?? _stopwatch();

  /// 測試換成假的。
  static ScrollBoost instance = ScrollBoost(
    platform: !kIsWeb && Platform.isAndroid ? _ChannelPlatform() : null,
    preferences: SharedPreferences.getInstance,
    system: () async =>
        '${(await AppVersion.current()).buildNumber} '
        '${Platform.operatingSystemVersion}',
  );

  /// 停下多久就放掉。連續甩動之間的空檔比這短，不必每一下重新要求。
  static const Duration idle = Duration(milliseconds: 200);

  /// 放手後多久開始比：在這之前手機還沒降速，有沒有要求都一樣快。
  static const Duration settle = Duration(milliseconds: 300);

  /// 兩邊各要這麼多次捲動、這麼多幀才下結論。
  static const int scrollsNeeded = 4;
  static const int framesNeeded = 240;

  /// 中位數至少快一成才算有效。
  static const double worthwhile = 0.9;

  final ScrollBoostPlatform? _platform;
  final Future<SharedPreferences> Function() _preferences;

  /// 現在的夜讀與系統版本。
  final Future<String> Function() _system;
  final Duration Function() _now;

  /// true 每次捲動都要求，false 不再要求，null 還在比。
  bool? get verdict => _verdict;
  bool? _verdict;

  /// 問過這台手機、讀過上次的結果才開始；第一次捲動時才問。
  Future<void>? _loading;
  bool _ready = false;

  Timer? _watch;
  bool _holding = false;
  Duration _movedAt = Duration.zero;
  Duration? _flingAt;

  final _Samples _held = _Samples();
  final _Samples _plain = _Samples();

  /// 這次捲動已經算進 [_Samples.scrolls]。
  bool _counted = false;

  /// 還沒收到耗時的滑行幀，是不是有要求時畫的。
  final _pending = <int, bool>{};

  /// 正文跟著手指或慣性動了一次。[frame] 是正在畫的那一幀。
  void moved({required bool flinging, required int frame}) {
    final platform = _platform;
    if (platform == null || _verdict == false) return;
    if (!_ready) {
      unawaited(_loading ??= _load(platform));
      return;
    }
    final now = _now();
    _movedAt = now;
    if (_watch == null) {
      _counted = false;
      _holding = _verdict ?? _held.scrolls <= _plain.scrolls;
      if (_holding) platform.hold();
      _watch = Timer.periodic(idle, (_) => _check(platform));
    }
    if (_verdict != null) return;
    if (!flinging) {
      _flingAt = null;
      return;
    }
    if (now - (_flingAt ??= now) < settle) return;
    _pending[frame] = _holding;
    if (_counted) return;
    _counted = true;
    (_holding ? _held : _plain).scrolls++;
  }

  void _check(ScrollBoostPlatform platform) {
    if (_now() - _movedAt >= idle) {
      rest();
    } else if (_holding) {
      platform.hold();
    }
  }

  /// 畫面停了或離開閱讀器：放掉。
  void rest() {
    _watch?.cancel();
    _watch = null;
    _flingAt = null;
    if (_holding) _platform?.release();
    _holding = false;
  }

  /// 引擎一批一批交回每一幀的耗時。
  void recordFrameTimings(List<ui.FrameTiming> timings) {
    if (_pending.isEmpty || timings.isEmpty) return;
    for (final timing in timings) {
      final held = _pending.remove(timing.frameNumber);
      if (held == null) continue;
      (held ? _held : _plain).micros.add(
        timing.buildDuration.inMicroseconds +
            timing.rasterDuration.inMicroseconds,
      );
    }
    // 沒有送去繪製的幀不會收到回報。
    _pending.removeWhere((frame, _) => frame <= timings.last.frameNumber);
    if (_verdict == null && _held.enough && _plain.enough) _decide();
  }

  void _decide() {
    final held = _held.median, plain = _plain.median;
    final better = held <= plain * worthwhile;
    _verdict = better;
    _pending.clear();
    if (!better) rest();
    AppLog.put(
      '捲動時維持處理器速度：${better ? '有效，保留' : '沒有變快，不使用'}'
      '（滑行中一幀中位數 ${_ms(plain)} → ${_ms(held)} 毫秒）',
    );
    unawaited(_save(better));
  }

  static String _ms(int micros) => (micros / 1000).toStringAsFixed(1);

  Future<void> _load(ScrollBoostPlatform platform) async {
    if (!await platform.supported()) {
      _verdict = false;
      return;
    }
    final saved = (await _preferences()).getString(PreferKey.scrollBoost);
    final system = await _system();
    if (saved == '1 $system') _verdict = true;
    if (saved == '0 $system') _verdict = false;
    _ready = true;
  }

  Future<void> _save(bool better) async => (await _preferences()).setString(
    PreferKey.scrollBoost,
    '${better ? 1 : 0} ${await _system()}',
  );

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }
}

final class _Samples {
  int scrolls = 0;
  final List<int> micros = <int>[];

  bool get enough =>
      scrolls >= ScrollBoost.scrollsNeeded &&
      micros.length >= ScrollBoost.framesNeeded;

  int get median => (micros.toList()..sort())[micros.length ~/ 2];
}

final class _ChannelPlatform implements ScrollBoostPlatform {
  static const MethodChannel _channel = MethodChannel(
    'night_reader/scroll_boost',
  );

  @override
  Future<bool> supported() async {
    try {
      return await _channel.invokeMethod<bool>('supported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  void hold() => unawaited(_channel.invokeMethod<void>('hold'));

  @override
  void release() => unawaited(_channel.invokeMethod<void>('release'));
}
