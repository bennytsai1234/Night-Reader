import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

/// 最近的紀錄：最近的動作（開始、停止、做完、App 進出背景）、最近的錯誤
/// （`AppLog.e` 與帶錯誤的日誌）與最近的一般日誌，隨時存進 [fileName]。
/// 「關於夜讀 → App 日誌」顯示這次與上次開啟的整份。
///
/// 崩潰日誌只附動作與錯誤（[renderForCrash]）：Dart 的錯誤當場附上這次的；
/// 夜讀在系統層崩潰時自己來不及寫，下次開啟時把上次留下的這份連同系統記的
/// 結束原因一起寫進去（`ProcessExits`）。
///
/// 三種分開留：書源校驗時規則 JS 的訊息一下就幾十則，不能把「按了停止」這種
/// 動作與書源 isolate 的錯誤擠掉。只存在手機上，要使用者自己複製或分享才會
/// 送出；網址裡的帳號密碼與書源網址選項、token 這類欄位與 Cookie、
/// Authorization 的值先遮掉再記（[redact]），出錯時也不記當時要寫或讀到的
/// 內容（備忘、書名、正文、網站的回應，[withoutWrittenValues]）。
abstract final class CrashTrail {
  static const int maxActions = 30;
  static const int maxErrors = 20;
  static const int maxLogs = 60;

  /// 一則最長幾個字：錯誤訊息可能附上整頁網頁。
  static const int maxLineLength = 300;

  /// 一則錯誤最長幾個字：多留堆疊最上面幾格（[errorFrames]），看得出錯在哪。
  static const int maxErrorLength = 600;
  static const int errorFrames = 3;

  /// 還沒存的這一批裡只有一般日誌時，第一則最多等多久：每個網路請求都有
  /// 一則，每次存都是整份重寫。
  static const Duration logWriteDelay = Duration(seconds: 5);

  /// 這一批裡有錯誤時，第一則最多等多久。動作馬上存（App 進到背景也是動作，
  /// 前面的日誌跟著存好）。
  static const Duration errorWriteDelay = Duration(milliseconds: 500);

  /// 只看一則開頭這麼多字，後面反正不留：遮登入資料要整段比過，錯誤附上
  /// 整頁網頁時會卡住畫面。
  static const int _maxInput = 4000;

  static final ListQueue<String> _actions = ListQueue<String>();
  static final ListQueue<String> _errors = ListQueue<String>();
  static final ListQueue<String> _logs = ListQueue<String>();
  static final int _sessionStart = DateTime.now().millisecondsSinceEpoch;
  static DateTime Function() _now = DateTime.now;

  static File? _file;

  /// 還沒存的這一批：第一則記下到現在多久、整批最多等多久（照其中最急的）。
  /// 都存好了是 null。後來的只會把期限提前，不會往後推。
  static ({Stopwatch age, Duration limit})? _unsaved;
  static Future<void>? _writing;
  static Timer? _timer;
  static ({int start, String text})? _previous;
  static ({int start, String text})? _previousShown;

  /// 上次開啟夜讀留下的紀錄與那次開啟的時刻；沒有時是 null。
  /// 開 App 時只讀進來，有人要看才遮（整份比一遍要好幾毫秒）。
  static ({int start, String text})? get previous => switch (_previous) {
    null => null,
    (:final start, :final text) => _previousShown ??= (
      start: start,
      text: redact(withoutStoredValues(text)),
    ),
  };

  /// 這次的紀錄存進 [directory]；先讀出上次留下的那份。開始之前記的先留在
  /// 記憶體，開始時一起存。
  static Future<void> start(Directory directory) async {
    final file = File('${directory.path}/$fileName');
    try {
      if (await file.exists()) _previous = _parse(await file.readAsString());
    } catch (_) {}
    _file = file;
    _schedule(Duration.zero);
  }

  static const String fileName = 'trail.log';

  static void action(String text) {
    _add(_actions, maxActions, text);
    _schedule(Duration.zero);
  }

  /// 錯誤不馬上存（[errorWriteDelay]）：書源出錯時一下就好幾則。
  /// 接著閃退的話，Dart 的錯誤當場從記憶體附進崩潰日誌，不靠這個檔。
  static void error(String text, {StackTrace? stackTrace}) {
    final frames = (stackTrace?.toString() ?? '')
        .split('\n')
        .map((frame) => frame.trim())
        .where((frame) => frame.isNotEmpty)
        .take(errorFrames);
    _add(
      _errors,
      maxErrors,
      [withoutWrittenValues(_head(text)), ...frames].join(' ← '),
      maxLength: maxErrorLength,
    );
    _schedule(errorWriteDelay);
  }

  static void log(String text) {
    _add(_logs, maxLogs, withoutWrittenValues(_head(text)));
    _schedule(logWriteDelay);
  }

  /// [text] 的開頭 [_maxInput] 字，切在空白：不把一段網址切成認不出來的半段。
  /// 空白離開頭太近時（一長串中間沒有空白）直接切，不然只剩開頭幾個字。
  static String _head(String text) {
    if (text.length <= _maxInput) return text;
    final space = text.lastIndexOf(RegExp(r'\s'), _maxInput);
    return '${text.substring(0, space > maxErrorLength ? space : _maxInput)}…';
  }

  /// 這次開啟到現在的整份紀錄：存進檔案、App 日誌顯示的。
  static String render() => _render(withLogs: true);

  /// 附在崩潰日誌裡的：只有動作與錯誤。
  static String renderForCrash() => _render(withLogs: false);

  static const String _logsHeader = '--- 最近的日誌 ---';

  /// 一般日誌那段的標頭行；每則紀錄前面都有時間，不會整行一樣。
  static final RegExp _logsHeaderLine = RegExp(
    '^${RegExp.escape(_logsHeader)}\$',
    multiLine: true,
  );

  static String _render({required bool withLogs}) {
    final buffer = StringBuffer()
      ..writeln('開啟夜讀：${_format(_sessionStart, full: true)}');
    void section(String header, ListQueue<String> lines) {
      buffer.writeln('\n$header');
      lines.forEach(buffer.writeln);
      if (lines.isEmpty) buffer.writeln('（沒有）');
    }

    section('--- 最近的動作 ---', _actions);
    section('--- 最近的錯誤 ---', _errors);
    if (withLogs) section(_logsHeader, _logs);
    return buffer.toString().trimRight();
  }

  /// [render] 存下的整份去掉一般日誌那段，同 [renderForCrash]：上次開啟
  /// 留下的那份附進崩潰日誌時用。一般日誌在新舊格式裡都是最後一段。
  static String withoutLogs(String text) {
    final header = _logsHeaderLine.firstMatch(text);
    if (header == null) return text;
    return text.substring(0, header.start).trimRight();
  }

  /// 這次開啟還沒記下任何東西。
  static bool get _sessionEmpty =>
      _actions.isEmpty && _errors.isEmpty && _logs.isEmpty;

  /// App 日誌顯示的：這次開啟的整份，接著上次開啟留下的（有的話）；兩次
  /// 都沒有紀錄時是空字串。
  static String renderWithPrevious() {
    if (_sessionEmpty && _previous == null) return '';
    final buffer = StringBuffer()
      ..writeln('=== 這次開啟 ===')
      ..writeln(render());
    final previous = CrashTrail.previous;
    if (previous != null) {
      buffer
        ..writeln('\n=== 上次開啟 ===')
        ..writeln(previous.text);
    }
    return buffer.toString().trimRight();
  }

  /// 清掉這次與上次開啟的紀錄（App 日誌的「清除」）：等檔案改寫好才完成，
  /// 寫不進去時丟出例外，舊的那份下次開啟還會回來。
  static Future<void> clear() async {
    _actions.clear();
    _errors.clear();
    _logs.clear();
    _previous = null;
    _previousShown = null;
    if (_file == null) return;
    _note(Duration.zero);
    await _drain();
    if (_lastWriteError case final error?) throw error;
  }

  /// 寫完正在寫的與還沒寫的。
  static Future<void> _drain() async {
    while (_writing != null || _unsaved != null) {
      _timer?.cancel();
      _timer = null;
      await (_writing ?? _write());
    }
  }

  static void _add(
    ListQueue<String> list,
    int max,
    String text, {
    int maxLength = maxLineLength,
  }) {
    var line = redact(text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim());
    if (line.length > maxLength) {
      line = '${line.substring(0, maxLength)}…';
    }
    list.add('${_format(_now().millisecondsSinceEpoch)} $line');
    while (list.length > max) {
      list.removeFirst();
    }
  }

  static void _schedule(Duration limit) {
    if (_file == null || !_note(limit)) return;
    if (_writing == null) _arm();
  }

  /// 記下還有沒存的；期限有沒有提前。
  static bool _note(Duration limit) {
    final unsaved = _unsaved;
    if (unsaved != null && unsaved.limit <= limit) return false;
    _unsaved = (age: unsaved?.age ?? (Stopwatch()..start()), limit: limit);
    return true;
  }

  /// 照這一批的期限排寫入，已經過了就馬上寫。
  static void _arm() {
    _timer?.cancel();
    _timer = null;
    final unsaved = _unsaved;
    if (unsaved == null) return;
    final left = unsaved.limit - unsaved.age.elapsed;
    if (left <= Duration.zero) {
      unawaited(_write());
    } else {
      _timer = Timer(left, _write);
    }
  }

  /// 同一時間只寫一次。寫的時候又有新的，寫完照它們的期限再寫。
  static Future<void> _write() => _writing ??= _writeOnce().whenComplete(() {
    _writing = null;
    _arm();
  });

  /// 先寫到暫存檔再換掉正式的那份：寫到一半被系統結束或空間不夠時，上一份
  /// 完整的還在。
  static Future<void> _writeOnce() async {
    final file = _file;
    if (file == null) return;
    _unsaved = null;
    try {
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        '$_sessionTag$_sessionStart\n${render()}\n',
        flush: true,
      );
      await temp.rename(file.path);
      _lastWriteError = null;
    } catch (error) {
      // 存不進去也不影響使用；App 日誌少了上次開啟的那份而已。清除時要知道。
      _lastWriteError = error;
    }
  }

  static Object? _lastWriteError;

  /// 登入值的欄位名稱，網址參數、表單、JSON 與標頭都照它認。前一組可以接在
  /// 別的字後面（`refresh_token`、`X-Auth-Token`），後一組要整個一樣。
  static const String _credentialName =
      r'token|passw(?:or)?d|pwd|secret|session_?id|signature|api[_-]?key|'
      r'credentials?|cookie|authorization';
  static const String _secretEnding = '$_credentialName|username';
  static const String _secretWhole =
      'auth|sid|ticket|sign|account|pass|(?:tele)?phone|mobile|email|'
      '帳號|账号|密碼|密码';
  static const String _secretName =
      '(?:[\\w.-]*(?:$_secretEnding)|$_secretWhole)';

  /// 有沒有任何一格可能是登入值。先找名稱後面的那個符號再往回比名稱：從
  /// 名稱找起的話，每個字都要把整串名稱試一遍，檢查更新一批失敗時會卡住畫面。
  static final RegExp _secretWord = RegExp(
    '[=\\s:"\'\\\\](?<=(?:$_secretEnding|$_secretWhole).)',
    caseSensitive: false,
    dotAll: true,
  );

  /// 代理寫成 `主機:埠@帳號@密碼`，或密碼裡有 `@`：分不出哪一段是主機，
  /// 整段不留。
  static final RegExp _manyAts = RegExp(
    r'''\b(\w+://)[^/\s"'@]+@[^/\s"'@]*@[^\s"',}]*''',
  );
  static final RegExp _urlUserInfo = RegExp(r'\b(\w+://)[^/\s@]+@');
  static final RegExp _encodedUserInfo = RegExp(
    r'(%3A%2F%2F)(?:(?!%2F|%3F|%40)[^\s&/?#])+%40',
    caseSensitive: false,
  );
  static final RegExp _secretParameter = RegExp(
    '((?:^|[?&;,{(\\s"\'])$_secretName=)[^&#\\s"]*',
    caseSensitive: false,
    multiLine: true,
  );
  static final RegExp _encodedParameter = RegExp(
    '((?:%3F|%26)$_secretName%3D)(?:(?!%26|%23)[^&#\\s"])*',
    caseSensitive: false,
  );

  /// JSON（跳脫過的也算）、JS 物件與 Map 印出來的一格。值有引號時到同一種
  /// 引號為止，沒有的到逗號或大括號為止；空的值看得出是空的。
  static final RegExp _secretField = RegExp(
    '((?<!\\\\)\\\\*["\']$_secretName\\\\*["\']|[{,]\\s*$_secretName)(\\s*:\\s*)'
    '(?!null\\b|\\\\*""|\\\\*\'\')'
    '(?:(\\\\*["\'])(?:(?!(?<!\\\\)\\3)[^\\n])*(?:\\3)?|'
    '[^\\s,{}\\[\\]"\'\\\\][^,}\\n]*)',
    caseSensitive: false,
  );
  static final RegExp _secretHeader = RegExp(
    r'''((?:set-)?cookie|authorization|\bx-[\w-]*(?:api[_-]?key|token|secret|auth))'''
    r'''(\\*["']?\s*[:=]\s*\\*["']?)'''
    r'''(?:="[^"\n]*"|[^"'\n}])+''',
    caseSensitive: false,
  );
  static final RegExp _authScheme = RegExp(
    r'\b(Bearer|Basic)\s+(?=\S*[\d=])[\w.~+/=-]{8,}',
    caseSensitive: false,
  );

  static final RegExp _credential = RegExp(
    '(?:$_credentialName)\\\\*["\']?\\s*[=:]\\s*\\\\*["\']?[^\\s"\'&,}\\\\]',
    caseSensitive: false,
  );

  /// [text] 裡有沒有帳密：給讀者自己打的字用，有就請他拿掉。帳號、手機這些
  /// 欄位與書源網址後面的選項本來就會寫到，不算；[redact] 遮的比這裡多。
  static bool hasCredential(String text) =>
      _urlUserInfo.hasMatch(text) ||
      _encodedUserInfo.hasMatch(text) ||
      _authScheme.hasMatch(text) ||
      _credential.hasMatch(text);

  /// 遮掉 [text] 裡網址的帳號密碼與書源網址選項、看起來像登入資料的欄位，
  /// 與 Cookie、Authorization 的值。崩潰日誌寫檔與讀出時也用它。
  static String redact(String text) {
    var out = _withoutUrlOptions(text);
    if (out.contains('@')) {
      out = out
          .replaceAllMapped(_manyAts, (m) => '${m[1]}***')
          .replaceAllMapped(_urlUserInfo, (m) => '${m[1]}***@');
    }
    out = out.replaceAllMapped(_authScheme, (m) => '${m[1]} ***');
    if (out.contains('%')) {
      out = out
          .replaceAllMapped(_encodedUserInfo, (m) => '${m[1]}***%40')
          .replaceAllMapped(_encodedParameter, (m) => '${m[1]}***');
    }
    // 大部分的紀錄（每個網路請求一則）沒有登入欄位，不用逐格比。
    if (!_secretWord.hasMatch(out)) return out;
    return out
        .replaceAllMapped(_secretParameter, (m) => '${m[1]}***')
        .replaceAllMapped(
          _secretField,
          (m) => '${m[1]}${m[2]}${m[3] ?? ''}***${m[3] ?? ''}',
        )
        .replaceAllMapped(_secretHeader, (m) => '${m[1]}${m[2]}***');
  }

  static final RegExp _optionsStart = RegExp(r',\s*(?=\{)');
  static final RegExp _webUrl = RegExp('https?://', caseSensitive: false);

  /// 往前找網址時停在這些字：網址裡不會有。
  static const String _notInUrl = ' \t\r\n{}"\'<>';

  /// 書源網址後面的選項（`網址,{"body":…,"headers":…}`）是要送出的表單與
  /// 標頭，欄位名稱由網站定，認不出哪一格是登入值：整段不留。找不到結尾時
  /// 留到這一行為止。
  static String _withoutUrlOptions(String text) {
    if (!_webUrl.hasMatch(text)) return text;
    final buffer = StringBuffer();
    var from = 0;
    for (final match in _optionsStart.allMatches(text)) {
      if (match.start < from) continue;
      var end = match.start;
      while (end > from && text[end - 1] == ' ') {
        end--;
      }
      var start = end;
      while (start > from && !_notInUrl.contains(text[start - 1])) {
        start--;
      }
      if (!_webUrl.hasMatch(text.substring(start, end))) continue;
      buffer
        ..write(text.substring(from, match.end))
        ..write('{…}');
      from = _optionsEnd(text, match.end);
    }
    return from == 0 ? text : (buffer..write(text.substring(from))).toString();
  }

  /// [start] 的 `{` 對應的 `}` 之後；引號裡的括號不算。
  static int _optionsEnd(String text, int start) {
    var depth = 0;
    String? quote;
    for (var i = start; i < text.length; i++) {
      final char = text[i];
      if (char == r'\') {
        i++;
      } else if (quote != null) {
        if (char == quote) quote = null;
      } else if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '{') {
        depth++;
      } else if (char == '}' && --depth == 0) {
        return i + 1;
      }
    }
    final lineEnd = text.indexOf('\n', start);
    return lineEnd < 0 ? text.length : lineEnd;
  }

  static const String _writtenStart =
      r'(Causing statement[^:]*: [\s\S]*?, parameters: )';
  static final RegExp _writtenValues = RegExp('$_writtenStart[\\s\\S]*');
  static final RegExp _storedWrittenValues = RegExp(
    '$_writtenStart'
    r'[\s\S]*?(?=\n(?:=== (?:Device|Error|StackTrace|最近的|上次結束|結束前的)|'
    r'--- 最近的(?:動作|錯誤|日誌) ---|={20}|\d\d:\d\d:\d\d )|$)',
  );

  static const String _formatErrorMark = 'FormatException: ';
  static final RegExp _formatPlace = RegExp(
    r'\(at (?:line \d+, )?(?:character|offset) \d+\)',
  );
  static final RegExp _formatPointer = RegExp(r'^ *\^');

  /// 以前的版本把位置、讀到的內容與 `^` 存成一行；太長被截短的沒有 `^`。
  static final RegExp _storedFormatSource = RegExp(
    r'(\(at (?:line \d+, )?character \d+\)) (?!←)(?:.* \^|.*…$)',
  );

  /// 格式錯誤的原文是原因與位置，下一行是那個位置讀到的內容，再下一行用
  /// `^` 指出來：內容那兩行拿掉。沒寫位置的，內容直接接在下一行、認不出在
  /// 哪裡結束，從那裡起整段不留；[stored] 是整份日誌，後面還有別則，不能這樣。
  static String _withoutFormatSources(String text, {bool stored = false}) {
    if (!text.contains(_formatErrorMark)) return text;
    final lines = text.split('\n');
    final kept = <String>[];
    for (var i = 0; i < lines.length; i++) {
      final at = lines[i].lastIndexOf(_formatErrorMark);
      if (at < 0) {
        kept.add(lines[i]);
        continue;
      }
      kept.add(
        stored
            ? lines[i].replaceAllMapped(_storedFormatSource, (m) => m[1]!)
            : lines[i],
      );
      if (!_formatPlace.hasMatch(lines[i].substring(at))) {
        if (!stored) break;
      } else if (i + 2 < lines.length &&
          _formatPointer.hasMatch(lines[i + 2])) {
        lines[i + 2] = lines[i + 2].replaceFirst(_formatPointer, '');
        i++;
      } else if (!stored && i + 2 == lines.length) {
        break;
      }
    }
    return kept.join('\n');
  }

  /// Dart 送出請求前檢查標頭，把整個值寫進錯誤的說明（Cookie 或登入標頭裡
  /// 有換行、中文這類字時）。太長被截短的沒有結尾的引號，遮到這一行為止。
  static final RegExp _headerValue = RegExp(
    r'(Invalid HTTP header field (?:name|value): )"(?:[^"\\\n]|\\.)*"?',
  );

  static String _withoutHeaderValue(String text) =>
      text.replaceAllMapped(_headerValue, (m) => '${m[1]}***');

  /// 錯誤的文字會附上當時的內容：資料庫的是這次要寫的值，格式不對的是讀到
  /// 的那一段（可能是網站的回應、登入資料或備忘），標頭不對的是標頭的值。
  /// 原因與位置照留。認不出內容在哪裡結束的，從那裡起整段不留；堆疊要另外
  /// 接，不要併進 [text]。
  static String withoutWrittenValues(String text) => _withoutFormatSources(
    _withoutHeaderValue(text)
        .replaceFirstMapped(_writtenValues, (m) => '${m[1]}（不記內容）'),
  );

  /// 存下的整份日誌：以前的版本寫過這些內容，讀出時每一處各自去掉。資料庫
  /// 的留到下一段標頭或下一則紀錄（開頭有時間）為止。
  static String withoutStoredValues(String text) => _withoutFormatSources(
    _withoutHeaderValue(text)
        .replaceAllMapped(_storedWrittenValues, (m) => '${m[1]}（不記內容）'),
    stored: true,
  );

  /// 一則錯誤的文字，可以存檔、複製或分享的樣子。
  static String shareable(String text) => redact(withoutWrittenValues(text));

  static const String _sessionTag = 'session ';

  static ({int start, String text})? _parse(String content) {
    final newline = content.indexOf('\n');
    if (newline < 0 || !content.startsWith(_sessionTag)) return null;
    final start = int.tryParse(content.substring(_sessionTag.length, newline));
    final text = content.substring(newline + 1).trim();
    if (start == null || !_hasEntries(text)) return null;
    return (start: start, text: text);
  }

  /// [render] 存下的整份裡有沒有任何一則紀錄（不只開啟時間與各段標頭）。
  static bool _hasEntries(String text) => text.split('\n').any((line) {
    final trimmed = line.trim();
    return trimmed.isNotEmpty &&
        trimmed != '（沒有）' &&
        !trimmed.startsWith('開啟夜讀：') &&
        !trimmed.startsWith('--- ');
  });

  static final DateFormat _time = DateFormat('HH:mm:ss');
  static final DateFormat _fullTime = DateFormat('yyyy-MM-dd HH:mm:ss');

  static String _format(int ms, {bool full = false}) =>
      (full ? _fullTime : _time).format(
        DateTime.fromMillisecondsSinceEpoch(ms),
      );

  /// 寫完正在寫的那一次（測試用）。
  @visibleForTesting
  static Future<void> flushForTesting() => _drain();

  @visibleForTesting
  static void resetForTesting({DateTime Function()? now}) {
    _actions.clear();
    _errors.clear();
    _logs.clear();
    _file = null;
    _unsaved = null;
    _writing = null;
    _timer?.cancel();
    _timer = null;
    _previous = null;
    _previousShown = null;
    _lastWriteError = null;
    _now = now ?? DateTime.now;
  }
}
