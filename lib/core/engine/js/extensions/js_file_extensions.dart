import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/path_boundary.dart';
import 'package:path/path.dart' as p;

import '../js_encode_utils.dart';
import '../js_extensions_base.dart';
import '../rule_js_budget.dart';
import 'capped_inflate.dart';
import 'js_blocking_tasks.dart';

/// 規則一次最多讀進多少文字（`readTxtFile`、`getTxtInFolder`、`importScript`
/// 的本機檔、`getZipStringContent`）：整本小說的 TXT 多在 10 MiB 內，取
/// 32 MiB。
const int maxRuleTextBytes = 32 << 20;

/// 規則一次最多拿到多少位元組（`readFile`、`getZipByteArrayContent`）：位元組
/// 以 JS 陣列交給規則，一個約 20 位元組（見 `JsEngine.memoryLimit`），8 MiB
/// 已經要用掉大半的 JS 記憶體。
const int maxRuleByteArray = 8 << 20;

/// `unzipFile` 解出的一個檔最多多大（解開時整個放在記憶體裡）。
const int maxUnzipEntryBytes = 64 << 20;

/// `unzipFile` 一次解出的總量上限：書源下載整本書的壓縮檔，解開多在數十
/// MiB，取 512 MiB。照實際解出的量算，不信壓縮檔頭寫的大小。
const int maxUnzipTotalBytes = 512 << 20;

/// 規則 JS 的檔案函式，照 Legado：路徑都相對書源的檔案資料夾
/// （[AppStoragePaths.sourceFilesDir]；Legado 是 `externalCache`），
/// `downloadFile`、`unzipFile` 傳回的也是相對路徑。出了這個資料夾就丟
/// 「非法路徑」：Legado 放行到上一層，夜讀的上一層是 App 的暫存資料夾
/// （更新的安裝檔、備份），再上一層就是設定與資料庫（ADR 0088）。
///
/// 資料夾在哪要問平台，第一次交給網路 isolate 問（[BlockingCall]，
/// ADR 0034），之後記住；讀寫檔案在這裡直接做，下載交給網路 isolate。
///
/// AI 試跑書源時（在草稿裡，[BaseSource.inDraftVariables]，ADR 0054）寫檔、
/// 刪檔、解壓只在這份草稿自己的資料夾
/// （[AppStoragePaths.sourceFileDraftsDirName]），讀檔先找草稿的、再找書源
/// 檔案資料夾的；正式的檔案改不了、刪不了。
extension JsFileExtensions on JsExtensionsBase {
  void injectFileExtensions() {
    // java.getFile(path)：書源檔案資料夾裡的完整路徑，JS 包成 java.io.File。
    // 試跑時草稿裡有、或正式的也沒有時給草稿的，正式的有就給正式的（只能讀）。
    onBlocking('getFile', (path) => _readableFile('$path').path);

    // java.io.File 的方法：[動作, 路徑]，照 Java File 各自的做法（delete
    // 不刪有東西的資料夾、mkdir 與 createNewFile 不建上層資料夾）。路徑是
    // `java.getFile` 給的完整路徑，只能在書源的檔案資料夾裡。
    onBlocking('_fileOp', (args) {
      final list = args as List;
      final raw = '${list[1]}';
      if (!p.isAbsolute(raw)) throw const FileSystemException('非法路徑');
      // 試跑時路徑可以是草稿的或正式的；改動只准草稿的。
      final writeRoot = _cacheRoot();
      final readRoot = _realRoot();
      final path = pathInside(writeRoot, raw)
          ? _inside(writeRoot, raw)
          : _inside(readRoot, raw);
      final writable = pathInside(writeRoot, path);
      final type = FileSystemEntity.typeSync(path);
      final exists = type != FileSystemEntityType.notFound;
      bool attempt(void Function() action) {
        if (!writable) return false;
        try {
          action();
          return true;
        } on FileSystemException {
          return false;
        }
      }

      return switch (list[0]) {
        'canonical' => path,
        'exists' => exists,
        'isFile' => type == FileSystemEntityType.file,
        'isDirectory' => type == FileSystemEntityType.directory,
        'length' =>
          type == FileSystemEntityType.file ? File(path).lengthSync() : 0,
        'lastModified' =>
          exists ? FileStat.statSync(path).modified.millisecondsSinceEpoch : 0,
        'delete' => switch (type) {
          FileSystemEntityType.notFound => false,
          FileSystemEntityType.directory => attempt(Directory(path).deleteSync),
          _ => attempt(File(path).deleteSync),
        },
        'mkdirs' =>
          !exists && attempt(() => Directory(path).createSync(recursive: true)),
        'mkdir' => !exists && attempt(Directory(path).createSync),
        'createNewFile' => !exists && attempt(File(path).createSync),
        'list' =>
          type == FileSystemEntityType.directory
              ? [
                  for (final entity in Directory(path).listSync())
                    p.basename(entity.path),
                ]
              : null,
        final op => throw UnsupportedError('java.io.File 沒有 $op'),
      };
    });

    onBlocking('readFile', (path) {
      final file = _readableFile('$path');
      if (!file.existsSync()) return null;
      _checkSize(file.lengthSync(), maxRuleByteArray);
      return file.readAsBytesSync();
    });

    // java.readTxtFile(path[, charset])：沒給字元集時自動偵測。
    onBlocking('readTxtFile', (payload) {
      final args = payload as List;
      final file = _readableFile('${args[0]}');
      if (!file.existsSync()) return '';
      _checkSize(file.lengthSync(), maxRuleTextBytes);
      return _decode(file.readAsBytesSync(), args.length > 1 ? args[1] : null);
    });

    // java.deleteFile(path)：資料夾連裡面的一起刪（同 Legado）。
    onBlocking('deleteFile', (path) {
      final target = _cacheFile('$path').path;
      return _deleteQuietly(target, FileSystemEntity.typeSync(target));
    });

    // java.downloadFile(url)：照書源的請求（網址選項 type 當副檔名）下載到
    // 書源的檔案資料夾，傳回相對路徑。downloadFile(十六進位, url) 是舊寫法：內容
    // 已經在手上，只寫檔。
    onBlocking('downloadFile', (payload) {
      final args = payload as List;
      final hex = args.length > 1 ? args[0]?.toString() : null;
      final url = '${args.length > 1 ? args[1] : args[0]}';
      final request = AnalyzeUrl(url, source: source);
      final type = request.type ?? (hex == null ? _suffix(url) : null);
      if (type == null) return '';
      // type 只當副檔名：帶路徑的不下載。
      if (type.contains(RegExp(r'[/\\\x00]'))) {
        throw const FileSystemException('非法路徑');
      }
      final name = '${JsEncodeUtils.md5Encode16(url)}.$type';
      final root = _cacheRoot();
      final file = File(_inside(root, p.join(root, name)));
      final bytes = hex == null
          ? BlockingCall.run(responseBytes(request)) as Uint8List
          : _hexDecode(hex);
      file
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      return '${p.separator}$name';
    });

    // unzipFile、unArchiveFile：解到書源檔案資料夾的 ArchiveTemp/<檔名的 md5>，
    // 傳回這個相對路徑。夜讀只解 zip。
    for (final channel in ['unzipFile', 'unArchiveFile']) {
      onBlocking(channel, (zipPath) {
        if ('$zipPath'.isEmpty) return '';
        final zip = _readableFile('$zipPath');
        final folder = p.join(
          'ArchiveTemp',
          JsEncodeUtils.md5Encode16(p.basename(zip.path)),
        );
        final out = Directory(p.join(_cacheRoot(), folder));
        if (out.existsSync()) out.deleteSync(recursive: true);
        out.createSync(recursive: true);
        final outRoot = canonicalPath(out.path);
        var total = 0;
        for (final entry in ZipDecoder().decodeBytes(zip.readAsBytesSync())) {
          if (!entry.isFile || entry.isSymbolicLink) continue;
          final target = canonicalPath(
            p.normalize(p.join(outRoot, entry.name.replaceAll(r'\', '/'))),
          );
          if (!p.isWithin(outRoot, target)) {
            AppLog.w('java.unzipFile 略過跑出資料夾的項目: ${entry.name}');
            continue;
          }
          final bytes = _unzipEntry(
            entry,
            min(maxUnzipEntryBytes, maxUnzipTotalBytes - total),
          );
          total += bytes.length;
          File(target)
            ..createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        }
        return folder;
      });
    }

    // java.getTxtInFolder(path)：資料夾裡每個檔案照各自偵測的字元集讀出來，
    // 換行接在一起，讀完刪掉資料夾（同 Legado）。試跑時讀到正式的資料夾不刪。
    onBlocking('getTxtInFolder', (path) {
      if ('$path'.isEmpty) return '';
      final folder = Directory(_readableFile('$path').path);
      if (!folder.existsSync()) return '';
      final files = folder.listSync().whereType<File>().toList();
      _checkSize(
        files.fold(0, (sum, file) => sum + file.lengthSync()),
        maxRuleTextBytes,
      );
      final texts = [
        for (final file in files) _decode(file.readAsBytesSync(), null),
      ];
      if (pathInside(_cacheRoot(), folder.path)) {
        folder.deleteSync(recursive: true);
      }
      return texts.join('\n');
    });

    // getZipByteArrayContent(url, path)、getZipStringContent(url, path[,
    // charset])：url 是網址時照書源的請求抓，不是時當十六進位的內容。
    onBlocking('getZipByteArrayContent', (payload) {
      final args = payload as List;
      return _zipEntry('${args[0]}', '${args[1]}', maxRuleByteArray);
    });
    onBlocking('getZipStringContent', (payload) {
      final args = payload as List;
      final bytes = _zipEntry('${args[0]}', '${args[1]}', maxRuleTextBytes);
      if (bytes == null) return '';
      return _decode(bytes, args.length > 2 ? args[2] : null);
    });
  }

  List<int>? _zipEntry(String url, String path, int limit) {
    final bytes = RegExp(r'^https?://', caseSensitive: false).hasMatch(url)
        ? BlockingCall.run(responseBytes(AnalyzeUrl(url, source: source)))
              as Uint8List
        : _hexDecode(url);
    final entry = ZipDecoder().decodeBytes(bytes).findFile(path);
    if (entry == null) {
      AppLog.d('getZipContent 未發現內容: $path');
      return null;
    }
    return _unzipEntry(entry, limit);
  }

  /// 解開 [entry]，解出超過 [limit] 就算規則用掉太多記憶體。照實際解出的量
  /// 算：壓縮檔頭寫的大小可以造假，一小段能解出幾百 MB。deflate（zip 幾乎
  /// 都是）自己邊解邊數（[inflateCapped]）：archive 套件一次解完整個檔才交出
  /// 來。其他壓縮方式交給 archive，解完再看。
  static Uint8List _unzipEntry(ArchiveFile entry, int limit) {
    final Uint8List? bytes;
    final content = entry.rawContent;
    if (content is ZipFile &&
        (content.compressionMethod == CompressionType.deflate ||
            content.compressionMethod == CompressionType.none)) {
      final raw = content.getStream(decompress: false);
      final start = raw.position;
      final compressed = raw.toUint8List();
      raw.setPosition(start);
      bytes = content.compressionMethod == CompressionType.deflate
          ? inflateCapped(compressed, raw: true, limit: limit)
          : (compressed.length > limit ? null : compressed);
    } else {
      final out = OutputMemoryStream();
      entry.decompress(out);
      bytes = out.length > limit ? null : out.getBytes();
    }
    if (bytes == null) RuleJsBudget.exceedCurrent(RuleJsLimit.memory);
    return bytes;
  }

  /// 要讀進來的 [size] 超過 [limit] 時，算規則用掉太多記憶體。
  static void _checkSize(int size, int limit) {
    if (size > limit) RuleJsBudget.exceedCurrent(RuleJsLimit.memory);
  }

  /// 刪掉 [path]（資料夾連裡面的一起），刪掉了傳回 true。
  static bool _deleteQuietly(String path, FileSystemEntityType type) {
    try {
      switch (type) {
        case FileSystemEntityType.notFound:
          return false;
        case FileSystemEntityType.directory:
          Directory(path).deleteSync(recursive: true);
        default:
          File(path).deleteSync();
      }
      return true;
    } on FileSystemException catch (e) {
      AppLog.w('規則 JS 刪不掉 $path: $e');
      return false;
    }
  }

  /// [charset] 沒給時自動偵測（Legado `EncodingDetect.getEncode`）。
  static String _decode(List<int> bytes, Object? charset) => charset == null
      ? EncodingDetect.decode(Uint8List.fromList(bytes))
      : Charsets.decode(bytes, charset.toString());

  /// 書源檔案資料夾裡的 [path]（Legado `getFile`）：開頭有沒有 `/` 都接在
  /// 資料夾後面（同 Legado 的 `cachePath + path`）；跑出資料夾就丟出。試跑
  /// 時是草稿資料夾裡的：寫檔、刪檔用這個。
  File _cacheFile(String path) => _fileIn(_cacheRoot(), path);

  /// 要讀的 [path]：試跑時草稿資料夾裡有就用草稿的，沒有再找書源檔案資料夾
  /// 的；兩邊都沒有時是草稿的（之後寫在那裡）。不在試跑時同 [_cacheFile]。
  File _readableFile(String path) {
    final draft = _cacheFile(path);
    if (BaseSource.draftVariables == null ||
        FileSystemEntity.typeSync(draft.path) !=
            FileSystemEntityType.notFound) {
      return draft;
    }
    final real = _fileIn(_realRoot(), path);
    return FileSystemEntity.typeSync(real.path) == FileSystemEntityType.notFound
        ? draft
        : real;
  }

  static File _fileIn(String root, String path) {
    final relative = path.replaceFirst(RegExp(r'^[/\\]+'), '');
    return File(_inside(root, p.join(root, relative)));
  }

  /// [path] 解開捷徑後的實際位置；不在 [root]（解開捷徑後的）裡就丟出，
  /// [root] 本身算在裡面。
  static String _inside(String root, String path) {
    if (path.contains('\x00')) throw const FileSystemException('非法路徑');
    if (!pathInside(root, path)) throw const FileSystemException('非法路徑');
    return canonicalPath(p.normalize(path));
  }

  /// 規則寫檔的資料夾（建好、解開捷徑後的）：書源的檔案資料夾；試跑時是
  /// 這份草稿自己的（[AppStoragePaths.sourceFileDraftsDirName]）。
  String _cacheRoot() {
    final draft = BaseSource.draftVariables;
    if (draft == null) return _realRoot();
    final dir = p.join(
      p.dirname(_realRoot()),
      AppStoragePaths.sourceFileDraftsDirName,
      draft,
    );
    Directory(dir).createSync(recursive: true);
    return canonicalPath(dir);
  }

  /// 書源的檔案資料夾（建好、解開捷徑後的）：書源 isolate 啟動時就知道在
  /// 哪；不知道時交給網路 isolate 問平台。
  String _realRoot() {
    final dir = p.normalize(
      AppStoragePaths.knownSourceFilesPath ??
          BlockingCall.run(sourceFilesDirPath()) as String,
    );
    Directory(dir).createSync(recursive: true);
    return canonicalPath(dir);
  }

  /// 網址最後一段的副檔名（Legado `UrlUtil.getSuffix`）：不是 1 到 5 個
  /// 英數字時用 `ext`。
  static String _suffix(String url) {
    final noOption = url.split(RegExp(r'\s*,\s*(?=\{)')).first;
    final last = noOption.split('/').last.split('?').first.split('#').first;
    final dot = last.lastIndexOf('.');
    final suffix = dot < 0 ? '' : last.substring(dot + 1);
    return RegExp(r'^[a-zA-Z0-9]{1,5}$').hasMatch(suffix) ? suffix : 'ext';
  }

  static Uint8List _hexDecode(String hex) {
    final clean = hex.length.isOdd ? '0$hex' : hex;
    return Uint8List.fromList([
      for (var i = 0; i < clean.length; i += 2)
        int.parse(clean.substring(i, i + 2), radix: 16),
    ]);
  }

  /// `java.importScript` 的本機路徑（相對書源的檔案資料夾）。
  String readCacheText(String path) {
    final file = _readableFile(path);
    if (!file.existsSync()) return '';
    _checkSize(file.lengthSync(), maxRuleTextBytes);
    return _decode(file.readAsBytesSync(), null);
  }
}
