import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../diagnostics/app_log_service.dart';
import '../storage/app_storage_paths.dart';
import 'app_font.dart';
import 'imported_fonts.dart';
import 'phone_font.dart';

/// 一套字型目前的狀態。
sealed class FontStatus {
  const FontStatus();
}

/// 還沒下載。
final class FontMissing extends FontStatus {
  const FontMissing();
}

/// 下載中；[progress] 是 0–1。
final class FontDownloading extends FontStatus {
  const FontDownloading(this.progress);
  final double progress;
}

/// 已下載並註冊，可以用。
final class FontReady extends FontStatus {
  const FontReady();
}

/// 下載或載入失敗；可以再試。
final class FontFailed extends FontStatus {
  const FontFailed();
}

/// 下載、核對並註冊 [AppFont] 的字型檔（ADR 0045）。
///
/// 檔案放在支援資料夾的 `fonts/`，先寫成 `.part`，大小與 SHA-256 都對才改成
/// 正式檔名，所以正式檔存在就代表完整。註冊（`FontLoader`）一套只做一次；
/// 每次有字型變成可用，[changes] 通知一次，用到字型的地方（主題、閱讀設定）
/// 聽它重建或重排。
class FontLibrary {
  FontLibrary({
    this._dio,
    Future<Directory> Function()? directoryLoader,
    Future<void> Function(String family, Uint8List bytes)? register,
    ReadPhoneFont? readPhoneFont,
    @visibleForTesting AppFontFile? Function(AppFont font)? fileOf,
  }) : _directoryLoader = directoryLoader ?? _defaultDirectory,
       _register = register ?? _registerFont,
       _phone = PhoneFont(register ?? _registerFont, read: readPhoneFont),
       _fileOf = fileOf ?? ((font) => font.file);

  /// App 共用的那一份。
  static FontLibrary instance = FontLibrary();

  final Dio? _dio;
  final Future<Directory> Function() _directoryLoader;
  final Future<void> Function(String family, Uint8List bytes) _register;
  final AppFontFile? Function(AppFont font) _fileOf;

  final Map<AppFont, ValueNotifier<FontStatus>> _status = {};
  final Map<AppFont, Future<bool>> _pending = {};
  final ValueNotifier<int> _changes = ValueNotifier(0);

  final PhoneFont _phone;
  Future<void>? _refreshing;
  bool _refreshAgain = false;

  /// 讀過手機字型了。App 與正文都用別的字型、檔案也都在時不讀：那一份十幾 MB，
  /// 讀了排版引擎會一直留著。
  bool _phoneReady = false;

  /// 手機字型還沒讀好以前，App 與正文各自沿用原本的字族。
  String? _lastAppFamily;
  String? _lastBodyFamily;

  /// 要用手機字型（選了它，或選的字型還不能用）時先呼叫，讀好才換上
  /// （[familyOf]）；讀過就不再讀。
  Future<void> preparePhoneFont() =>
      _phoneReady ? Future.value() : _refreshing ?? refreshPhoneFont();

  /// 回到前景時核對手機有沒有換字型。沒用過手機字型就不必看。
  Future<void> recheckPhoneFont() =>
      _phoneReady || _refreshing != null ? refreshPhoneFont() : Future.value();

  /// 連續回到前景時仍以最後一次讀到的手機字型為準。
  Future<void> refreshPhoneFont() {
    _refreshAgain = true;
    return _refreshing ??= _refresh();
  }

  Future<void> _refresh() async {
    try {
      while (_refreshAgain) {
        _refreshAgain = false;
        final before = {
          if (_phoneReady)
            _phone.family
          else ...[
            _lastAppFamily,
            _lastBodyFamily,
          ],
        };
        await _phone.refresh();
        _phoneReady = true;
        if (before.any((family) => family != _phone.family)) _changes.value++;
      }
    } finally {
      _refreshing = null;
    }
  }

  late final _imported = ImportedFonts(_directoryLoader, _register);

  List<AppFont> get imported => _imported.fonts;
  String nameOf(AppFont font) => _imported.nameOf(font);

  Future<AppFont?> importFont(String path, {ChooseFontFace? chooseFace}) async {
    final font = await _imported.add(path, chooseFace);
    if (font != null) _ready(font);
    return font;
  }

  Future<void> removeImported(AppFont font) async {
    await _imported.remove(font);
    _notifier(font).value = const FontMissing();
    _changes.value++;
  }

  void _ready(AppFont font) {
    if (_notifier(font).value is FontReady) return;
    _notifier(font).value = const FontReady();
    _changes.value++;
  }

  AppFont _appFont = AppFont.system;
  AppFont get appFont => _appFont;

  /// 跟著 App 的正文即使已經打開，也要在切換到已載入的字型時重排。
  void setAppFont(AppFont value) {
    if (_appFont == value) return;
    _lastAppFamily = familyOf(_appFont);
    _appFont = value;
    _changes.value++;
  }

  AppFont _resolve(AppFont font) => font == AppFont.followApp ? _appFont : font;

  /// 字型可用或 App 的選擇改變時通知。
  Listenable get changes => _changes;

  ValueListenable<FontStatus> status(AppFont font) => _notifier(_resolve(font));

  ValueNotifier<FontStatus> _notifier(AppFont font) => _status.putIfAbsent(
    font,
    () => ValueNotifier(
      !font.isImported && _fileOf(font) == null
          ? const FontReady()
          : const FontMissing(),
    ),
  );

  /// 選的字型還不能用時，退回手機字型。null 交給平台排字。
  /// 正文取用時才記住它的字族，包含明選和 App 同一套的情況。
  /// 介面或選單查詢其他字型時不能改到這份紀錄。
  String? familyOf(AppFont selection, {bool forReader = false}) {
    final previous = forReader && selection != AppFont.followApp
        ? _lastBodyFamily
        : _lastAppFamily;
    final family =
        _loadedFamily(_resolve(selection)) ??
        (_phoneReady ? _phone.family : previous);
    if (forReader) _lastBodyFamily = family;
    return family;
  }

  /// 匯入或下載、已經可以用的字型；其他是 null。
  String? _loadedFamily(AppFont font) => switch (_notifier(font).value) {
    FontReady() when font.isImported => ImportedFonts.familyOf(font),
    FontReady() => _fileOf(font)?.family,
    _ => null,
  };

  /// 開 App 時呼叫：選了的字型已經下載過就載入（等它好，第一幀就是這套
  /// 字）；還沒下載的在背景下載，好了再換上。手機字型只在有地方要用、或要
  /// 暫時頂替時才讀。
  Future<void> start(Iterable<AppFont> selected) async {
    final fonts = selected.map(_resolve).toSet();
    final loads = <Future<void>>[
      if (fonts.any((font) => !font.isImported && _fileOf(font) == null))
        preparePhoneFont(),
    ];
    await _deleteLeftoverParts();
    try {
      await _imported.open();
    } catch (error, stack) {
      // 清單暫時讀不到時，已選的手機或下載字型仍可正常使用。
      AppLog.e('讀取匯入字型清單失敗', error: error, stackTrace: stack);
    }
    for (final font in fonts) {
      final spec = _fileOf(font);
      if (!font.isImported && spec == null) continue;
      if (font.isImported || await _isComplete(await _fileFor(font), spec!)) {
        loads.add(ensure(font));
      } else {
        // 下載好以前先用手機的。
        loads.add(preparePhoneFont());
        unawaited(ensure(font));
      }
    }
    await Future.wait(loads);
  }

  /// 讓 [font] 可以用：沒下載就下載、核對，再註冊。回傳是否可以用。同一套
  /// 同時被要求時共用同一次下載。
  Future<bool> ensure(AppFont selection) {
    final font = _resolve(selection);
    final spec = _fileOf(font);
    if (!font.isImported && spec == null) {
      return preparePhoneFont().then((_) => true);
    }
    if (_notifier(font).value is FontReady) return Future.value(true);
    return _pending.putIfAbsent(font, () async {
      try {
        if (font.isImported) {
          await _imported.load(font);
          _ready(font);
          return true;
        }
        final file = await _fileFor(font);
        if (!await _isComplete(file, spec!)) await _download(font, spec, file);
        try {
          await _register(spec.family, await file.readAsBytes());
        } catch (_) {
          // 大小對但註不了冊（檔案壞了）：丟掉，下次再選就重新下載，不會一直
          // 拿同一個壞檔重試。
          if (await file.exists()) await file.delete();
          rethrow;
        }
        _ready(font);
        return true;
      } catch (error, stack) {
        AppLog.e(
          '字型 ${font.label} 下載或載入失敗: $error',
          error: error,
          stackTrace: stack,
        );
        await preparePhoneFont();
        _notifier(font).value = const FontFailed();
        return false;
      } finally {
        // 這段一定先 await 過（[_fileFor]），結束時已經放進 [_pending]；
        // 直接移掉，失敗後馬上再要時才會重新來過，不會拿到這次的結果。
        _pending.remove(font)?.ignore();
      }
    });
  }

  Future<void> _download(AppFont font, AppFontFile spec, File file) async {
    final status = _notifier(font)..value = const FontDownloading(0);
    unawaited(preparePhoneFont());
    await file.parent.create(recursive: true);
    final partial = File('${file.path}.part');
    try {
      await (_dio ?? _plainDio()).download(
        spec.url,
        partial.path,
        onReceiveProgress: (received, total) {
          final size = total > 0 ? total : spec.bytes;
          status.value = FontDownloading((received / size).clamp(0.0, 1.0));
        },
      );
      if (await partial.length() != spec.bytes ||
          await _sha256(partial.path) != spec.sha256) {
        throw StateError('${spec.fileName} 下載的內容和預期的不同');
      }
      await partial.rename(file.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }

  /// 上次下載到一半 App 就被關掉留下的 `.part`。只在開 App 時清，那時還沒有
  /// 任何下載在跑。
  Future<void> _deleteLeftoverParts() async {
    try {
      final dir = await _directoryLoader();
      if (!await dir.exists()) return;
      await for (final entry in dir.list()) {
        if (entry is File && entry.path.endsWith('.part')) await entry.delete();
      }
    } catch (error) {
      AppLog.e('清字型暫存檔失敗: $error');
    }
  }

  /// 字型只從固定的網址下載：不用書源的網路層（Cookie、Cloudflare 處理、
  /// 請求紀錄），請求不帶任何個人資料。
  static Dio _plainDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );

  Future<File> _fileFor(AppFont font) async =>
      File(p.join((await _directoryLoader()).path, _fileOf(font)!.fileName));

  /// 正式檔只在核對過後才改名出現，所以存在且大小對就是完整的。
  static Future<bool> _isComplete(File file, AppFontFile spec) async =>
      await file.exists() && await file.length() == spec.bytes;

  /// 十幾 MB 的雜湊放到背景算，不佔畫面的執行緒。
  static Future<String> _sha256(String path) => Isolate.run(
    () => sha256.convert(File(path).readAsBytesSync()).toString(),
  );

  static Future<Directory> _defaultDirectory() async =>
      Directory(p.join((await AppStoragePaths.supportDir()).path, 'fonts'));

  static Future<void> _registerFont(String family, Uint8List bytes) =>
      (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
}
