import 'dart:async';
import 'dart:io';

/// 閱讀器取不到正文時，依錯誤訊息與已知正文特徵推測最可能的原因。
///
/// 只用來決定提示文字與是否適合自動換源；不確定時一律回 [unknown]，把
/// 決定權留給使用者的「重試／換源／借本章」按鈕。
enum ReaderErrorCause {
  sourceDown,
  network,
  emptyContent,
  loginRequired,
  antiTheft,
  paywall,
  chapterMissing,
  unknown,
}

enum ReaderErrorConfidence { low, medium, high }

class ReaderErrorDiagnosis {
  const ReaderErrorDiagnosis({
    required this.cause,
    required this.confidence,
    required this.reason,
    required this.suggestion,
    required this.autoFallbackEligible,
  });

  final ReaderErrorCause cause;
  final ReaderErrorConfidence confidence;

  /// 給使用者看的簡短原因。
  final String reason;

  /// 建議的下一步（畫面提示用）。
  final String suggestion;

  /// 是否適合在背景自動換到健康書源（只在高信心、且不是網路／登入問題時）。
  final bool autoFallbackEligible;

  bool get isConfident => confidence != ReaderErrorConfidence.low;

  String get label => switch (cause) {
    ReaderErrorCause.sourceDown => '書源無法使用',
    ReaderErrorCause.network => '網路連線異常',
    ReaderErrorCause.emptyContent => '章節正文是空的',
    ReaderErrorCause.loginRequired => '書源需要登入或驗證',
    ReaderErrorCause.antiTheft => '正文疑似防盜或亂碼',
    ReaderErrorCause.paywall => '章節需要付費或訂閱',
    ReaderErrorCause.chapterMissing => '找不到這個章節',
    ReaderErrorCause.unknown => '閱讀內容暫時無法顯示',
  };
}

class ReaderErrorDiagnoser {
  const ReaderErrorDiagnoser();

  static final RegExp _login = RegExp(
    r'登入|登录|login|log in|請先登入|请先登录|需要登入|需要登录|驗證碼|验证码|'
    r'請驗證|请验证|登入後|登录后',
    caseSensitive: false,
  );

  static final RegExp _paywall = RegExp(
    r'付費|付费|vip|訂閱|订阅|購買|购买|充值|解鎖|解锁|章節購買|章节购买',
    caseSensitive: false,
  );

  static final RegExp _antiTheft = RegExp(
    r'防盜|防盗|亂碼|乱码|反爬|校驗|校验|內容錯亂|内容错乱|字元異常|'
    r'章节内容异常|章節內容異常|內容異常|内容异常|不是正文|正文錯誤|正文错误',
    caseSensitive: false,
  );

  static final RegExp _empty = RegExp(
    r'內容為空|内容为空|沒有內容|没有内容|正文為空|正文为空|空的章節|空的章节|'
    r'empty content|內容不存在|内容不存在|暫無內容|暂无内容',
    caseSensitive: false,
  );

  static final RegExp _network = RegExp(
    r'SocketException|TimeoutException|Connection|Network|網路|网络|連線逾時|'
    r'连接超时|無法連線|无法连接|連不上|连不上|DNS|Failed host lookup|'
    r'offline|離線|离线',
    caseSensitive: false,
  );

  static final RegExp _sourceDown = RegExp(
    r'500|502|503|504|伺服器|服务器|書源|书源|站點|站点|網站|网站|'
    r'無法存取|无法访问|服務不可用|服务不可用|timeout|連線失敗|连接失败|'
    r'request failed|status code',
    caseSensitive: false,
  );

  static final RegExp _chapterMissing = RegExp(
    r'找不到章節|找不到章节|章節不存在|章节不存在|目錄不存在|目录不存在|'
    r'404|not found|章節已被刪除|章节已被删除',
    caseSensitive: false,
  );

  /// [error] 可以是例外物件、錯誤字串或 `null`；[content] 若已拿到正文，會
  /// 先判斷它是不是空字串或明顯亂碼。
  ReaderErrorDiagnosis diagnose(Object? error, {String? content}) {
    final text = error?.toString() ?? '';
    final trimmedContent = content?.trim() ?? '';

    if (content != null &&
        trimmedContent.isNotEmpty &&
        _looksLikeEmptyNotice(trimmedContent)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.emptyContent,
        confidence: ReaderErrorConfidence.high,
        reason: '書源回傳的章節是空的或只有提示文字',
        suggestion: '已嘗試換源；也可以重試或換一個書源',
        autoFallbackEligible: true,
      );
    }

    if (_login.hasMatch(text)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.loginRequired,
        confidence: ReaderErrorConfidence.high,
        reason: '書源需要登入或通過驗證才能看正文',
        suggestion: '請先登入書源，或換一個不需要登入的書源',
        autoFallbackEligible: false,
      );
    }

    if (_paywall.hasMatch(text)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.paywall,
        confidence: ReaderErrorConfidence.high,
        reason: '這一章在目前書源需要付費或訂閱',
        suggestion: '可以換源，或只借這一章',
        autoFallbackEligible: false,
      );
    }

    if (_antiTheft.hasMatch(text) ||
        (content != null && _looksLikeGarbled(trimmedContent))) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.antiTheft,
        confidence: ReaderErrorConfidence.high,
        reason: '正文疑似防盜亂碼或不是這本書的內容',
        suggestion: '建議換源或重新驗證書源',
        autoFallbackEligible: true,
      );
    }

    if (_empty.hasMatch(text) || (content != null && trimmedContent.isEmpty)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.emptyContent,
        confidence: ReaderErrorConfidence.high,
        reason: '章節正文是空的',
        suggestion: '已嘗試換源；也可以重試或換一個書源',
        autoFallbackEligible: true,
      );
    }

    if (_chapterMissing.hasMatch(text)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.chapterMissing,
        confidence: ReaderErrorConfidence.medium,
        reason: '找不到這一章',
        suggestion: '可以重試、換源，或借這一章的內容',
        autoFallbackEligible: false,
      );
    }

    if (_network.hasMatch(text) ||
        error is SocketException ||
        error is TimeoutException) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.network,
        confidence: ReaderErrorConfidence.medium,
        reason: '網路連線異常或逾時',
        suggestion: '檢查網路後重試',
        autoFallbackEligible: false,
      );
    }

    if (_sourceDown.hasMatch(text)) {
      return const ReaderErrorDiagnosis(
        cause: ReaderErrorCause.sourceDown,
        confidence: ReaderErrorConfidence.medium,
        reason: '目前書源暫時連不上或回應失敗',
        suggestion: '已嘗試換源；也可以重試或手動換源',
        autoFallbackEligible: true,
      );
    }

    return const ReaderErrorDiagnosis(
      cause: ReaderErrorCause.unknown,
      confidence: ReaderErrorConfidence.low,
      reason: '閱讀內容暫時無法顯示',
      suggestion: '可以重試、換源，或借這一章的內容',
      autoFallbackEligible: false,
    );
  }

  bool _looksLikeEmptyNotice(String content) {
    final text = content.replaceAll(RegExp(r'\s'), '');
    if (text.isEmpty) return true;
    const hints = [
      '加载失败',
      '加載失敗',
      '章节内容为空',
      '章節內容為空',
      '请登录',
      '請登入',
      '内容不存在',
      '內容不存在',
      '正在手打中',
      '請稍後再試',
      '请稍后再试',
    ];
    return text.length < 80 && hints.any(text.contains);
  }

  bool _looksLikeGarbled(String content) {
    if (content.isEmpty) return false;
    final runes = content.runes.toList();
    if (runes.length < 40) return false;
    final pua = runes.where((r) => r >= 0xE000 && r <= 0xF8FF).length;
    final controls = runes
        .where((r) => r < 0x20 && r != 0x09 && r != 0x0A && r != 0x0D)
        .length;
    final replacement = runes.where((r) => r == 0xFFFD).length;
    return (pua + controls + replacement) / runes.length > 0.15;
  }
}
