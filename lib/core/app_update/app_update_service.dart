import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../network/network_service.dart';

/// AppUpdateService - 查 GitHub Release 的最新版本資訊。
///
/// 只負責 HTTP + 版本比對。SharedPreferences、UI、下載安裝都在他處。
class AppUpdateService {
  AppUpdateService({Dio? dio, Future<String> Function()? currentVersionLoader})
    : _dio = dio ?? NetworkService().appDio,
      _currentVersionLoader = currentVersionLoader ?? _defaultCurrentVersion;

  static const _releasesUrl =
      'https://api.github.com/repos/bennytsai1234/night-reader/releases';

  final Dio _dio;
  final Future<String> Function() _currentVersionLoader;

  static Future<String> _defaultCurrentVersion() async {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  }

  /// 取得比目前版本新、且附 APK 的 release。回 `null` 表示確定沒新版；
  /// 連線失敗或 API 回應異常時丟出例外，呼叫端才分得出「已是最新」與「檢查失敗」。
  ///
  /// [includeBeta] 為 false 時只看正式版；為 true 時連測試版一起挑版本最高的一個。
  /// 回傳的 [UpdateInfo.updateLog] 是從目前版本更新上去會收到的說明，見 [_notesSince]。
  Future<UpdateInfo?> checkLatest({bool includeBeta = false}) async {
    final current = ReleaseVersion.tryParse(await _currentVersionLoader());
    if (current == null) return null;
    final releases = await _fetchSince(current);

    final published = _published(releases).toList()
      ..sort((a, b) => b.$1.compareTo(a.$1));

    for (final (version, data) in published) {
      if (version.compareTo(current) <= 0) break;
      if (!includeBeta && _isBeta(version, data)) continue;
      if (_parseRelease(data) == null) continue;
      return _parseRelease(
        data,
        updateLog: _notesSince(
          published,
          current,
          version,
          includeBeta: includeBeta,
        ),
      );
    }
    return null;
  }

  /// 一次讀一頁（GitHub 一頁最多 100 筆）、新的在前，讀到版本不大於 [current]
  /// 的正式版（目前版本所在的那一輪從那裡開始）或清單讀完為止：更新說明要用到
  /// 目前版本之後的每一版，以及這一輪已經收過的說明（[_notesSince]）。
  ///
  /// 每次開 App 都會查，多半沒有新版：先只要最新的 [_recentSize] 筆，讀到上面
  /// 說的正式版、或裡面沒有更新的版本就夠了，不必每次抓一整頁。
  Future<List<dynamic>> _fetchSince(ReleaseVersion current) async {
    final recent = await _fetch<List<dynamic>>(
      '$_releasesUrl?per_page=$_recentSize&page=1',
    );
    if (recent.length < _recentSize ||
        _reachesCycle(recent, current) ||
        _upToDate(recent, current)) {
      return recent;
    }
    final releases = <dynamic>[];
    for (var page = 1; page <= maxPages; page++) {
      final batch = await _fetch<List<dynamic>>(
        '$_releasesUrl?per_page=$_pageSize&page=$page',
      );
      releases.addAll(batch);
      if (batch.length < _pageSize || _reachesCycle(batch, current)) break;
    }
    return releases;
  }

  /// [releases] 裡已公布、認得版號的版本。
  static Iterable<(ReleaseVersion, Map<String, dynamic>)> _published(
    List<dynamic> releases,
  ) sync* {
    for (final data in releases) {
      if (data is! Map<String, dynamic> || data['draft'] == true) continue;
      final tagName = data['tag_name'];
      final version = tagName is String
          ? ReleaseVersion.tryParse(tagName)
          : null;
      if (version != null) yield (version, data);
    }
  }

  /// 讀到不大於 [current] 的正式版了。
  static bool _reachesCycle(List<dynamic> releases, ReleaseVersion current) =>
      _published(releases).any(
        (release) =>
            !_isBeta(release.$1, release.$2) &&
            release.$1.compareTo(current) <= 0,
      );

  /// 最新的這幾筆裡看得到目前或更早的版本，而且沒有一版比它新。
  static bool _upToDate(List<dynamic> releases, ReleaseVersion current) {
    final versions = [for (final (version, _) in _published(releases)) version];
    return versions.isNotEmpty &&
        versions.every((version) => version.compareTo(current) <= 0);
  }

  /// 開 App 先讀的筆數：兩個正式版之間多半不到這麼多個測試版。
  static const int _recentSize = 20;

  static const int _pageSize = 100;

  /// 一次最多讀幾頁：防 API 一直回滿頁時無止盡地翻下去。十頁是一千個發布，遠多於
  /// 兩個正式版之間會有的測試版數。「更新紀錄」往下接著讀時，一次湊版本也最多
  /// 讀這麼多頁。
  static const int maxPages = 10;

  static bool _isBeta(ReleaseVersion version, Map<String, dynamic> data) =>
      version.beta != null || data['prerelease'] == true;

  /// 從 [current] 更新到 [target] 會收到的說明：兩者之間每一版的說明，新的在前。
  ///
  /// 測試版的說明只寫那一版新增的條目（ADR 0049），跳過幾版也不會漏；正式版的說明是
  /// 整個版本的改動，[current] 和更早的版本已經列過的行、前面已經列出的行都不再重複。
  /// 只收正式版（[includeBeta] 為 false）時中間的測試版不算，它們的條目都在正式版
  /// 的整段說明裡。[published] 依版本由新到舊排好。
  static String _notesSince(
    List<(ReleaseVersion, Map<String, dynamic>)> published,
    ReleaseVersion current,
    ReleaseVersion target, {
    required bool includeBeta,
  }) {
    final seen = <String>{};
    final inRange = <String>[];
    for (final (version, data) in published) {
      final lines = ((data['body'] as String?) ?? '').split('\n');
      if (version.compareTo(current) <= 0) {
        seen.addAll(lines.map((line) => line.trim()));
      } else if (version.compareTo(target) <= 0 &&
          (includeBeta || !_isBeta(version, data))) {
        inRange.addAll(lines);
      }
    }
    final unique = [
      for (final line in inRange)
        if (line.trim().isEmpty || seen.add(line.trim())) line,
    ];
    return _compactUpdateNotes(unique);
  }

  /// 跨多個版本時只在「檢查更新」顯示重點；每一版的完整內容仍可在「更新紀錄」查看。
  /// 舊版曾把整組巢狀書源說明反覆發布，摘要只取頂層條列，避免重新顯示整組。
  static String _compactUpdateNotes(List<String> lines) {
    final full = lines.join('\n');
    final topLevel = [
      for (final line in lines)
        if (_markdownBullet.hasMatch(line)) line,
    ];
    final hasNested = lines.any(
      (line) => RegExp(r'^\s+[-*+]\s+').hasMatch(line),
    );
    if (topLevel.length <= 4 && full.runes.length <= 380 && !hasNested) {
      return full;
    }

    String? intro;
    for (final line in lines) {
      final text = line.trim();
      if (_markdownBullet.hasMatch(text)) break;
      if (text.isNotEmpty && !text.startsWith('#')) {
        intro = _shortNote(text, 95);
        break;
      }
    }

    final summary = <String>[
      if (intro != null) ...[intro, ''],
    ];
    final topics = <String>{};
    var displayed = 0;
    for (final line in topLevel) {
      var note = line.trim();
      final content = note.replaceFirst(_markdownBullet, '').trim();
      // 空的條列（網頁上編輯常留下的「- 」）不算一項。
      if (content.isEmpty) continue;
      final colon = content.indexOf('：');
      if (colon > 0 && colon <= 16) {
        if (!topics.add(content.substring(0, colon))) continue;
      }
      if (note.endsWith('：')) note = '$note相關功能已改善。';
      note = _shortNote(note, 110);
      // 預留最後一行「還有其他更新」的位置；不截斷完整的發版資料。
      if (summary.join('\n').runes.length + note.runes.length > 320) {
        continue;
      }
      summary.add(note);
      displayed++;
      if (displayed == 4) break;
    }

    final remaining = topLevel.length - displayed;
    summary.add(
      remaining > 0 ? '另有 $remaining 項改動，詳見「更新紀錄」。' : '完整內容請見「更新紀錄」。',
    );
    return summary.join('\n');
  }

  static String _shortNote(String value, int maxChars) {
    if (value.runes.length <= maxChars) return value;
    return '${String.fromCharCodes(value.runes.take(maxChars))}…';
  }

  /// 「更新紀錄」用的發布清單的第 [page] 頁（從 1 起，新的在前，一頁 [_pageSize]
  /// 筆），跳過 draft；頁面捲到底時再讀下一頁。
  ///
  /// [includeBeta] 為 false 時不含測試版，所以一頁裡的版本可能很少，甚至沒有。
  /// 不要求附 APK，只看版號與說明。
  Future<ReleaseNotesBatch> fetchReleaseNotes({
    bool includeBeta = false,
    int page = 1,
  }) async {
    final releases = await _fetch<List<dynamic>>(
      '$_releasesUrl?per_page=$_pageSize&page=$page',
    );
    final current = ReleaseVersion.tryParse(await _currentVersionLoader());
    final notes = <ReleaseNote>[];
    for (final data in releases) {
      if (data is! Map<String, dynamic> || data['draft'] == true) continue;
      final tagName = data['tag_name'] as String?;
      if (tagName == null || tagName.isEmpty) continue;
      final version = ReleaseVersion.tryParse(tagName);
      final beta = data['prerelease'] == true || version?.beta != null;
      if (beta && !includeBeta) continue;
      final publishedAt = data['published_at'] as String?;
      notes.add(
        ReleaseNote(
          versionName: tagName.replaceFirst(RegExp('^[vV]'), ''),
          publishedAt: publishedAt == null
              ? null
              : DateTime.tryParse(publishedAt)?.toLocal(),
          body: (data['body'] as String?) ?? '',
          isCurrent:
              version != null &&
              current != null &&
              version.compareTo(current) == 0,
        ),
      );
    }
    // 照讀到的筆數判斷，不照過濾後的：只看正式版時一頁裡正式版少，不代表讀完了。
    return ReleaseNotesBatch(
      notes: notes,
      isLastPage: releases.length < _pageSize,
    );
  }

  Future<T> _fetch<T>(String url) async {
    final response = await _dio.get<T>(url);
    final data = response.data;
    if (response.statusCode != 200 || data == null) {
      throw StateError('Release API 回應異常：${response.statusCode}');
    }
    return data;
  }

  /// 把一筆 release 轉成 [UpdateInfo]；沒有 tag 或沒有可安裝的 APK 時回 `null`。
  /// [updateLog] 沒給時用這一版自己的說明。
  static UpdateInfo? _parseRelease(
    Map<String, dynamic> data, {
    String? updateLog,
  }) {
    final tagName = data['tag_name'] as String?;
    final body = (data['body'] as String?) ?? '';
    final assets = (data['assets'] as List?) ?? const [];
    final htmlUrl = (data['html_url'] as String?) ?? '';
    if (tagName == null || tagName.isEmpty) return null;

    Map<String, dynamic>? apkAsset;
    String? apkDownloadUrl;
    for (final rawAsset in assets) {
      if (rawAsset is! Map<String, dynamic>) continue;
      final name = rawAsset['name'];
      final downloadUrl = rawAsset['browser_download_url'];
      final normalizedDownloadUrl = downloadUrl is String
          ? downloadUrl.trim()
          : null;
      if (name is! String ||
          !name.toLowerCase().endsWith('.apk') ||
          normalizedDownloadUrl == null ||
          !_isHttpUrl(normalizedDownloadUrl)) {
        continue;
      }
      apkAsset = rawAsset;
      apkDownloadUrl = normalizedDownloadUrl;
      break;
    }
    if (apkAsset == null) return null;

    return UpdateInfo(
      versionName: tagName.replaceFirst(RegExp('^[vV]'), ''),
      tagName: tagName,
      updateLog: updateLog ?? body,
      downloadUrl: apkDownloadUrl!,
      assetSize: (apkAsset['size'] as num?)?.toInt() ?? 0,
      releasePageUrl: htmlUrl,
    );
  }

  static bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }
}

/// 把 Release 說明（正式版取自 `CHANGELOG.md` 的段落，測試版是各 PR 的標題，見 ADR 0049）
/// 整理成給使用者看的純文字：
/// 保留介紹段落與條列，條列前綴統一成「•」，去掉標題、粗體、行內程式碼與連結的
/// Markdown 符號；段落之間最多留一個空行。
String releaseNotesForDisplay(String markdown) {
  final lines = <String>[];
  for (final raw in markdown.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty) {
      if (lines.isNotEmpty && lines.last.isNotEmpty) lines.add('');
      continue;
    }
    line = line.replaceFirst(_markdownHeading, '');
    final bullet = _markdownBullet.firstMatch(line);
    if (bullet != null) line = '• ${line.substring(bullet.end)}';
    line = line
        .replaceAllMapped(_markdownLink, (match) => match[1]!)
        .replaceAll('**', '')
        .replaceAll('`', '');
    lines.add(line);
  }
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  return lines.join('\n');
}

final _markdownHeading = RegExp(r'^#{1,6}\s+');
final _markdownBullet = RegExp(r'^[-*+]\s+');
final _markdownLink = RegExp(r'\[([^\]]*)\]\([^)]*\)');

/// 發布版號：正式版 `0.3.3`，或測試版 `0.3.4-beta.2`。
///
/// 同一個 `x.y.z` 的測試版排在正式版之前，測試版之間依序號比。
class ReleaseVersion implements Comparable<ReleaseVersion> {
  const ReleaseVersion(this.major, this.minor, this.patch, {this.beta});

  static final _pattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?$',
  );

  final int major;
  final int minor;
  final int patch;

  /// 測試版序號；正式版為 `null`。
  final int? beta;

  /// 解析 tag 或 App 版號；認不得的格式（含其他預發布標記）回 `null`。
  static ReleaseVersion? tryParse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    final beta = int.tryParse(match.group(4) ?? '');
    if (match.group(4) != null && beta == null) return null;
    return ReleaseVersion(major, minor, patch, beta: beta);
  }

  @override
  int compareTo(ReleaseVersion other) {
    for (final (a, b) in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    if (beta == other.beta) return 0;
    if (beta == null) return 1;
    if (other.beta == null) return -1;
    return beta!.compareTo(other.beta!);
  }
}

/// 「更新紀錄」的一筆：一個已發布的版本與它的更新說明。
class ReleaseNote {
  const ReleaseNote({
    required this.versionName,
    required this.publishedAt,
    required this.body,
    required this.isCurrent,
  });

  /// 去掉 `v` 前綴的版本字串，例如 `0.2.72` 或 `0.3.4-beta.2`。
  final String versionName;

  /// 發布時間（本地時區）；Release 沒標示時為 `null`。
  final DateTime? publishedAt;

  /// Release body 原文，顯示前經 [releaseNotesForDisplay] 整理。
  final String body;

  /// 是否為目前安裝的版本。
  final bool isCurrent;
}

/// 「更新紀錄」讀一頁的結果（[AppUpdateService.fetchReleaseNotes]）。
class ReleaseNotesBatch {
  const ReleaseNotesBatch({required this.notes, required this.isLastPage});

  /// 這一頁裡要列出的版本，新的在前。
  final List<ReleaseNote> notes;

  /// 這是最後一頁：再往下沒有更早的版本了。
  final bool isLastPage;
}

/// UpdateInfo - GitHub Release 的精簡視圖。
class UpdateInfo {
  const UpdateInfo({
    required this.versionName,
    required this.tagName,
    required this.updateLog,
    required this.downloadUrl,
    required this.assetSize,
    required this.releasePageUrl,
  });

  /// 去掉 `v` 前綴的版本字串，例如 `0.2.72` 或 `0.3.4-beta.2`。
  final String versionName;

  /// 原始 tag，例如 `v0.2.72`。
  final String tagName;

  /// 從目前版本更新到這一版會收到的說明（Markdown），顯示前經 [releaseNotesForDisplay] 整理。
  final String updateLog;

  /// APK 下載 URL。
  final String downloadUrl;

  /// APK 預期大小（bytes），用於確認下載完整；0 表示 Release 沒標示。
  final int assetSize;

  /// GitHub Release 頁 URL，下載失敗時 fallback 到瀏覽器。
  final String releasePageUrl;
}
