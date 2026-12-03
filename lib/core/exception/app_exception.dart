import 'package:night_reader/core/models/book/book_chapter.dart';

/// AppException - 應用程式例外基類 (原 Android exception/NoStackTraceException.kt)
abstract class AppException implements Exception {
  final String message;
  AppException(this.message);

  @override
  String toString() => message;
}

/// 編輯的書源在編輯頁開著時被刪掉，或併進同網站的另一個書源（ADR 0062）：
/// 存檔不把它寫回來。
class SourceGoneException extends AppException {
  SourceGoneException() : super('這個書源已經被刪掉，或併進同網站的另一個書源，沒有存');
}

/// ConcurrentException - 併發限制例外 (對標 ConcurrentException.kt)
class ConcurrentException extends AppException {
  final int waitTime;
  ConcurrentException(super.message, this.waitTime);
}

/// ContentEmptyException - 正文解析為空 (對標 ContentEmptyException.kt)
class ContentEmptyException extends AppException {
  ContentEmptyException(super.message);
}

/// TocEmptyException - 目錄解析為空 (對標 TocEmptyException.kt)
class TocEmptyException extends AppException {
  TocEmptyException(super.message);
}

/// RegexTimeoutException - 正規表達式執行超時 (對標 RegexTimeoutException.kt)
class RegexTimeoutException extends AppException {
  RegexTimeoutException(super.message);
}

/// EmptyFileException - 本地文件為空 (對標 EmptyFileException.kt)
class EmptyFileException extends AppException {
  EmptyFileException(super.message);
}

/// EpubFormatException - EPUB 讀不出書名、章節或文字
class EpubFormatException extends AppException {
  EpubFormatException(super.message);
}

/// 本地書這一章讀不出來（原檔不在、格式不支援、EPUB 轉不出文字、章節位置
/// 不對）：[message] 是給讀者看的原因，閱讀器照它顯示、匯出全書照它失敗。
class LocalBookContentException extends AppException {
  LocalBookContentException(super.message);
}

/// NoBooksDirException - 找不到書籍目錄 (對標 NoBooksDirException.kt)
class NoBooksDirException extends AppException {
  NoBooksDirException(super.message);
}

/// InvalidBooksDirException - 書籍目錄無效 (對標 InvalidBooksDirException.kt)
class InvalidBooksDirException extends AppException {
  InvalidBooksDirException(super.message);
}

/// NoStackTraceException - 傳統 Legacy 命名對位
class NoStackTraceException extends AppException {
  NoStackTraceException(super.message);
}

/// NetworkException - 網路請求失敗
class NetworkException extends AppException {
  final int? statusCode;
  final String? url;
  NetworkException(super.message, {this.statusCode, this.url});
}

/// ParsingException - 解析規則執行失敗
class ParsingException extends AppException {
  final String? rule;
  final String? mode;
  final String? url;
  final dynamic originalError;

  ParsingException(
    super.message, {
    this.rule,
    this.mode,
    this.url,
    this.originalError,
  });

  @override
  String toString() {
    final buffer = StringBuffer();
    if (mode != null) buffer.write('[$mode] ');
    buffer.write(message);
    if (rule != null) buffer.write('\n規則: $rule');
    if (url != null) buffer.write('\nURL: $url');
    if (originalError != null) buffer.write('\n原始錯誤: $originalError');
    return buffer.toString();
  }
}

/// 規則 JS 執行出錯、規則自己沒接住（對標 Rhino 丟出的錯誤）。規則照失敗
/// 處理，錯誤訊息不會被當成正文、網址或分類。
class RuleJsException extends AppException {
  RuleJsException(super.message, {this.code});

  /// 出錯時實際執行的 JS：`{{ }}` 這類代換已經做完，書源校驗的診斷拿來
  /// 看代進去的值長什麼樣。
  final String? code;
}

/// 規則 JS 碰到的資源上限（`RuleJsBudget`）。
enum RuleJsLimit {
  /// 執行太久：純 JS 計算、整條規則的時間或要等的呼叫次數超過上限。
  time('書源程式執行太久'),

  /// QuickJS 的記憶體用到上限。
  memory('書源程式用掉太多記憶體');

  const RuleJsLimit(this.reason);

  /// 給使用者看的原因。
  final String reason;
}

/// 規則 JS 碰到資源上限（[limit]）：這條規則失敗、不重跑，跑它的 JS 環境
/// 丟掉重建；書源校驗標成異常並隔離。
class RuleJsResourceLimitException extends RuleJsException {
  RuleJsResourceLimitException(this.limit) : super(limit.reason);

  final RuleJsLimit limit;
}

/// 付費章節（`BookChapter.isLocked`）：夜讀不抓、不買（ADR 0057）。
class LockedChapterException extends AppException {
  LockedChapterException() : super(lockedChapterNotice);
}

/// 書源要登入才讀得到（目錄或正文被登入牆擋住，見 `LoginWall`）。訊息一律
/// 含 [marker]：閱讀器與詳情頁拿到的失敗是存起來的文字，靠它認出要給
/// 「登入」的路（[describes]）。
class LoginCheckException extends AppException {
  final String? sourceUrl;
  LoginCheckException(super.message, {this.sourceUrl})
    : assert(message.contains(marker));

  static const String marker = '需要登入';

  /// [message] 是因為要登入才失敗的。
  static bool describes(String message) => message.contains(marker);
}

/// SourceException - 書源配置錯誤（缺少必要欄位等）
class SourceException extends AppException {
  final String? sourceUrl;
  SourceException(super.message, {this.sourceUrl});
}

/// AdultContentException - 18+ 內容限制
class AdultContentException extends AppException {
  AdultContentException(super.message);
}

/// DownloadException - 下載過程中的錯誤
class DownloadException extends AppException {
  final String? bookUrl;
  final int? chapterIndex;
  DownloadException(super.message, {this.bookUrl, this.chapterIndex});
}

/// 檔案或資料超過夜讀一次讀進記憶體的大小（#693）：[message] 是給讀者看的
/// 原因，呼叫端照現有的失敗畫面顯示，已經記過日誌的不再重記。
class ResourceLimitException extends AppException {
  ResourceLimitException(super.message);
}
