/// 同一本書在這一輪之後才下載的選取。每一段獨立保留，不把中間沒選的
/// 音訊或章節補進來。
typedef DownloadRange = ({String? fromUrl, String? toUrl, int totalCount});

/// DownloadTask - 下載任務模型
/// 用於持久化儲存下載隊列，確保 App 重啟後能恢復
class DownloadTask {
  static const int statusWaiting = 0;
  static const int statusDownloading = 1;
  static const int statusPaused = 2;
  static const int statusCompleted = 3;
  static const int statusFailed = 4;

  final String bookUrl;
  final String bookName;

  /// 要下載的範圍，起訖用章節網址記：書源在中間插章或刪章時序號會位移，
  /// 網址不會（ADR 0008）。null 表示從第一章／到目錄最後一章，整本的任務
  /// 兩端都是 null。開始下載時才對照當下的目錄換算成章節。
  final String? startChapterUrl;
  final String? endChapterUrl;
  final List<DownloadRange> pendingRanges;
  int currentChapterIndex;
  int status; // 0: 等待中, 1: 下載中, 2: 已暫停, 3: 已完成, 4: 失敗
  int totalCount;
  int successCount;
  int errorCount;
  int lastUpdateTime;

  /// 佇列中的順序（小的先下載）；上移／下移時寫回，重開 App 後保留。
  int sortOrder;
  String? lastErrorReason;
  String? lastErrorMessage;
  int? lastErrorChapterIndex;

  DownloadTask({
    required this.bookUrl,
    required this.bookName,
    this.startChapterUrl,
    this.endChapterUrl,
    this.currentChapterIndex = 0,
    this.status = 0,
    this.totalCount = 0,
    this.successCount = 0,
    this.errorCount = 0,
    this.lastUpdateTime = 0,
    this.sortOrder = 0,
    this.lastErrorReason,
    this.lastErrorMessage,
    this.lastErrorChapterIndex,
    Iterable<DownloadRange> pendingRanges = const [],
  }) : pendingRanges = pendingRanges.toList();

  /// 交接到下一段，保留這本書在佇列的位置。要等交接存好才能換掉原任務。
  DownloadTask nextRange() {
    final next = pendingRanges.first;
    return DownloadTask(
      bookUrl: bookUrl,
      bookName: bookName,
      sortOrder: sortOrder,
      startChapterUrl: next.fromUrl,
      endChapterUrl: next.toUrl,
      totalCount: next.totalCount,
      lastUpdateTime: DateTime.now().millisecondsSinceEpoch,
      pendingRanges: pendingRanges.skip(1),
    );
  }

  static Iterable<DownloadRange> _ranges(Object? value) sync* {
    if (value == null) return;
    final seen = <(String?, String?)>{};
    for (final item in value as List) {
      // 缺欄或格式不明不能解讀成「下載整本」。
      if (item is! Map ||
          !item.containsKey('startChapterUrl') ||
          !item.containsKey('endChapterUrl') ||
          item['totalCount'] is! int) {
        throw const FormatException('下載範圍不完整');
      }
      final from = item['startChapterUrl'] as String?;
      final to = item['endChapterUrl'] as String?;
      final count = item['totalCount'] as int;
      if (count < 0 || from == '' || to == '') {
        throw const FormatException('下載範圍錯誤');
      }
      if (seen.add((from, to))) {
        yield (fromUrl: from, toUrl: to, totalCount: count);
      }
    }
  }

  bool get isWaiting => status == statusWaiting;
  bool get isDownloading => status == statusDownloading;
  bool get isPaused => status == statusPaused;
  bool get isCompleted => status == statusCompleted;
  bool get isFailed => status == statusFailed;
  bool get hasFailures => errorCount > 0 || isFailed;

  /// 失敗時仍要保留這段的起訖與原因，供讀者重試。重開、還原和復原
  /// 刪除都和原地交接用同一個條件。
  bool get canAdvance =>
      isCompleted && !hasFailures && pendingRanges.isNotEmpty;

  /// 停在失敗：失敗了，或停下時有章節失敗（下載中、排隊中的不算）。能不能
  /// 重試還要看那一輪停住了沒（`DownloadService.canRetry`）。
  bool get endedWithFailures =>
      isFailed || (errorCount > 0 && !isDownloading && !isWaiting);

  /// 完整的失敗說明，包含章節位置（[unit] 是章、話或集）與處理方式。
  /// 沒有記錄說明時為 null。佇列的短提示使用 [lastErrorReason]。
  String? failureSummary({String unit = '章'}) {
    final message = lastErrorMessage ?? '';
    if (message.isEmpty) return null;
    return switch (lastErrorChapterIndex) {
      final index? => '第 ${index + 1} $unit：$message',
      null => message,
    };
  }

  void setFailure({
    required String reason,
    required String message,
    int? chapterIndex,
  }) {
    lastErrorReason = reason;
    lastErrorMessage = message;
    lastErrorChapterIndex = chapterIndex;
  }

  void clearFailure() {
    lastErrorReason = null;
    lastErrorMessage = null;
    lastErrorChapterIndex = null;
  }

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    return DownloadTask(
      bookUrl: json['bookUrl'],
      bookName: json['bookName'],
      pendingRanges: _ranges(json['pendingRanges']),
      // 舊版備份只有序號範圍，沒有網址：還原成整本。
      startChapterUrl: json['startChapterUrl'],
      endChapterUrl: json['endChapterUrl'],
      currentChapterIndex: json['currentChapterIndex'] ?? 0,
      status: json['status'] ?? 0,
      totalCount: json['totalCount'] ?? 0,
      successCount: json['successCount'] ?? 0,
      errorCount: json['errorCount'] ?? 0,
      lastUpdateTime: json['lastUpdateTime'] ?? 0,
      sortOrder: json['sortOrder'] ?? 0,
      lastErrorReason: json['lastErrorReason'],
      lastErrorMessage: json['lastErrorMessage'],
      lastErrorChapterIndex: json['lastErrorChapterIndex'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'bookUrl': bookUrl,
      'bookName': bookName,
      if (pendingRanges.isNotEmpty)
        'pendingRanges': [
          for (final range in pendingRanges)
            {
              'startChapterUrl': range.fromUrl,
              'endChapterUrl': range.toUrl,
              'totalCount': range.totalCount,
            },
        ],
      'startChapterUrl': startChapterUrl,
      'endChapterUrl': endChapterUrl,
      'currentChapterIndex': currentChapterIndex,
      'status': status,
      'totalCount': totalCount,
      'successCount': successCount,
      'errorCount': errorCount,
      'lastUpdateTime': lastUpdateTime,
      'sortOrder': sortOrder,
      'lastErrorReason': lastErrorReason,
      'lastErrorMessage': lastErrorMessage,
      'lastErrorChapterIndex': lastErrorChapterIndex,
    };
  }
}
