import 'package:night_reader/core/network/local_network.dart';

/// PC 本地書庫「發送到手機」的深鏈協議常數，和 `pc_service/README.md`
/// 「發送給手機協議（App 端對接）」保持一致。
const String receiveTransferScheme = 'nightreader';
const String receiveTransferHost = 'receive';
const int receiveTransferMaxBytes = 2 * 1024 * 1024 * 1024;
const Set<String> receiveTransferAllowedExtensions = {'epub', 'txt', 'cbz'};

final RegExp _tokenPattern = RegExp(r'^[A-Za-z0-9_-]{16,64}$');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// 接收流程失敗的原因；UI 照這個給讀者看得懂的訊息。
enum ReceiveTransferErrorKind {
  invalidLink,
  nonLocalNetwork,
  localNetworkPermission,
  unsupportedFormat,
  tooLarge,
  sizeMismatch,
  checksumMismatch,
  tokenExpired,
  tokenUsed,
  notFound,
  network,
  server,
  importFailed,
  cancelled,
}

class ReceiveTransferException implements Exception {
  const ReceiveTransferException(this.kind, {this.statusCode, this.detail});

  final ReceiveTransferErrorKind kind;
  final int? statusCode;
  final String? detail;

  @override
  String toString() => 'ReceiveTransferException($kind, $detail)';
}

/// PC 傳來的連載狀態；對應協議的 `unknown` / `serializing` / `completed`。
enum ReceiveTransferStatus {
  unknown,
  serializing,
  completed;

  static ReceiveTransferStatus? tryParse(String? raw) => switch (raw) {
    null || '' || 'unknown' => ReceiveTransferStatus.unknown,
    'serializing' => ReceiveTransferStatus.serializing,
    'completed' => ReceiveTransferStatus.completed,
    _ => null,
  };

  String get wireValue => name;
}

/// 解析並驗證過的 `nightreader://receive?...` 深鏈。
class ReceiveTransferRequest {
  const ReceiveTransferRequest({
    required this.downloadUrl,
    required this.token,
    required this.name,
    required this.author,
    required this.size,
    required this.sha256,
    required this.intro,
    required this.wordCount,
    required this.status,
    required this.category,
    required this.tags,
  });

  final Uri downloadUrl;
  final String token;
  final String name;
  final String author;
  final int size;

  /// 小寫十六進位。
  final String sha256;
  final String intro;
  final int? wordCount;
  final ReceiveTransferStatus status;
  final String category;
  final List<String> tags;

  /// 解析深鏈；格式不對、不是區域網路網址、超過大小上限時丟
  /// [ReceiveTransferException]。
  static ReceiveTransferRequest parse(Uri uri) {
    if (uri.scheme.toLowerCase() != receiveTransferScheme ||
        uri.host.toLowerCase() != receiveTransferHost ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }

    final Map<String, String> params;
    try {
      params = uri.queryParameters;
    } on FormatException {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }

    String required(String key) {
      final value = params[key]?.trim() ?? '';
      if (value.isEmpty) {
        throw const ReceiveTransferException(
          ReceiveTransferErrorKind.invalidLink,
        );
      }
      return value;
    }

    final urlText = required('url');
    final downloadUrl = Uri.tryParse(urlText);
    if (downloadUrl == null ||
        !downloadUrl.hasScheme ||
        downloadUrl.host.isEmpty ||
        downloadUrl.userInfo.isNotEmpty ||
        downloadUrl.hasFragment) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }
    final downloadScheme = downloadUrl.scheme.toLowerCase();
    if (downloadScheme != 'http' && downloadScheme != 'https') {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }
    if (!isLocalNetworkSourceUrl(urlText)) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.nonLocalNetwork,
      );
    }
    final segments = downloadUrl.pathSegments;
    if (segments.length != 3 ||
        segments[0] != 'api' ||
        segments[1] != 'transfer' ||
        !_tokenPattern.hasMatch(segments[2])) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }
    final token = segments[2];

    final name = required('name');
    final sizeText = required('size');
    final size = int.tryParse(sizeText);
    if (size == null || size <= 0) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }
    if (size > receiveTransferMaxBytes) {
      throw const ReceiveTransferException(ReceiveTransferErrorKind.tooLarge);
    }

    final sha256 = required('sha256').toLowerCase();
    if (!_sha256Pattern.hasMatch(sha256)) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }

    final statusText = params['status']?.trim() ?? '';
    final status = ReceiveTransferStatus.tryParse(statusText);
    if (status == null) {
      throw const ReceiveTransferException(
        ReceiveTransferErrorKind.invalidLink,
      );
    }

    final wordCountText = params['wordCount']?.trim() ?? '';
    int? wordCount;
    if (wordCountText.isNotEmpty) {
      final parsed = int.tryParse(wordCountText);
      if (parsed == null || parsed < 0) {
        throw const ReceiveTransferException(
          ReceiveTransferErrorKind.invalidLink,
        );
      }
      if (parsed > 0) wordCount = parsed;
    }

    final tags = (params['tags'] ?? '')
        .split(',')
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .toList(growable: false);

    return ReceiveTransferRequest(
      downloadUrl: downloadUrl,
      token: token,
      name: name,
      author: params['author']?.trim() ?? '',
      size: size,
      sha256: sha256,
      intro: params['intro']?.trim() ?? '',
      wordCount: wordCount,
      status: status,
      category: params['category']?.trim() ?? '',
      tags: tags,
    );
  }
}

/// 從 `Content-Disposition` 取出下載檔名（優先 RFC 5987 的 `filename*`），
/// 去掉路徑、控制字元與 Windows 不合法字元；拿不到有效檔名回傳 null。
String? parseContentDispositionFilename(String? header) {
  if (header == null || header.trim().isEmpty) return null;

  String? raw;
  final extended = RegExp(
    r"filename\*\s*=\s*([^']*)'[^']*'([^;]*)",
    caseSensitive: false,
  ).firstMatch(header);
  if (extended != null) {
    var value = extended.group(2)!.trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    try {
      raw = Uri.decodeComponent(value);
    } on ArgumentError {
      raw = null;
    }
  }

  if (raw == null || raw.trim().isEmpty) {
    final plain = RegExp(
      r'filename\s*=\s*(?:"((?:\\.|[^"\\])*)"|([^;]+))',
      caseSensitive: false,
    ).firstMatch(header);
    if (plain != null) {
      raw = plain.group(1) ?? plain.group(2);
      if (plain.group(1) != null) {
        raw = raw!.replaceAllMapped(
          RegExp(r'\\(.)'),
          (match) => match.group(1)!,
        );
      }
    }
  }

  if (raw == null) return null;
  return sanitizeReceivedFileName(raw);
}

/// 把伺服器給的檔名清成可以安全放進暫存資料夾的名字；不合法回傳 null。
String? sanitizeReceivedFileName(String raw) {
  var name = raw;
  final slash = name.lastIndexOf(RegExp(r'[/\\]'));
  if (slash >= 0) name = name.substring(slash + 1);

  name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
  name = name.replaceAll(RegExp(r'[<>:"|?*]'), '_');
  name = name.trim();
  while (name.endsWith('.') || name.endsWith(' ')) {
    name = name.substring(0, name.length - 1);
  }
  if (name.isEmpty || name == '.' || name == '..') return null;
  if (name.startsWith('.')) name = '_$name';

  final dot = name.lastIndexOf('.');
  var stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  if (_windowsReservedNames.contains(stem.split('.').first.toUpperCase())) {
    stem = '_$stem';
  }
  if (stem.length > 180) stem = stem.substring(0, 180);
  return '$stem$extension';
}

final Set<String> _windowsReservedNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 1; i <= 9; i++) 'COM$i',
  for (var i = 1; i <= 9; i++) 'LPT$i',
};

/// 取小寫副檔名（不含點）；沒有副檔名回傳空字串。
String receivedFileExtension(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot == fileName.length - 1) return '';
  return fileName.substring(dot + 1).toLowerCase();
}

bool isAllowedReceivedExtension(String extension) =>
    receiveTransferAllowedExtensions.contains(extension.toLowerCase());

/// 給讀者看的失敗說明（介面文字用繁體原文，由 UI 依語言轉換）。
String receiveTransferErrorMessage(
  ReceiveTransferException error,
) => switch (error.kind) {
  ReceiveTransferErrorKind.invalidLink => '這個傳書連結不完整或格式不正確。',
  ReceiveTransferErrorKind.nonLocalNetwork => '只接受同一個 WiFi 區域網路內的傳書連結。',
  ReceiveTransferErrorKind.localNetworkPermission =>
    '需要「附近裝置」權限才能連到同一 WiFi 的電腦。請到系統設定開啟夜讀的「附近裝置」權限後再接收。',
  ReceiveTransferErrorKind.unsupportedFormat => '這個檔案格式不支援，只接受 EPUB、TXT 或 CBZ。',
  ReceiveTransferErrorKind.tooLarge => '檔案超過 2 GB 上限，無法接收。',
  ReceiveTransferErrorKind.sizeMismatch => '下載的檔案大小與連結標示不符，已清除暫存檔；請在電腦上重新產生連結。',
  ReceiveTransferErrorKind.checksumMismatch =>
    '下載的檔案校驗不符（SHA-256），已清除暫存檔；請在電腦上重新產生連結。',
  ReceiveTransferErrorKind.tokenExpired => '傳書連結已過期，請在電腦上重新產生連結。',
  ReceiveTransferErrorKind.tokenUsed => '這個傳書連結已經使用過，請在電腦上重新產生。',
  ReceiveTransferErrorKind.notFound => '電腦端找不到這本書，或傳書連結已失效。',
  ReceiveTransferErrorKind.network => '無法連到電腦，請確認電腦仍在執行、手機和電腦在同一個 WiFi。',
  ReceiveTransferErrorKind.server =>
    error.statusCode == 409
        ? '電腦端表示這本書目前無法上傳（可能格式不能轉換或檔案不見了）。'
        : '電腦端回傳錯誤${error.statusCode != null ? '（HTTP ${error.statusCode}）' : ''}，無法下載。',
  ReceiveTransferErrorKind.importFailed =>
    '下載完成但無法加入書架${error.detail != null && error.detail!.isNotEmpty ? '：${error.detail}' : '。'}',
  ReceiveTransferErrorKind.cancelled => '已取消接收。',
};

/// 只有確定還沒開始吃 token 的失敗才值得重試；一次性連結失敗後重試會變成
/// 「已使用」，直接請讀者在電腦上重新產生連結。
bool isRetryableReceiveTransferError(ReceiveTransferException error) =>
    switch (error.kind) {
      ReceiveTransferErrorKind.network => true,
      ReceiveTransferErrorKind.server =>
        error.statusCode == null || error.statusCode! >= 500,
      _ => false,
    };

/// 顯示在接收確認面板的檔案大小。
String formatReceiveTransferSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb >= 100 ? 0 : 2)} GB';
}
