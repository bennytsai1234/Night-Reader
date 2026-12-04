// 幀預算量測中的同步讀寫檔（ADR 0037「CI 怎麼擋」）：主執行緒上同步讀寫檔
// 會讓那一幀停住等磁碟，落在動畫中就是掉幀的來源，和機器快慢無關。
//
// 量測跑在 [IOOverrides] 的 zone 裡：`measureNavigation`、`measureActivity`
// 從點下去那一下開始，直接呼叫 [recordFrames] 的測試從量第一幀開始（之前
// 自己做的動作不在 zone 裡）。zone 裡建立的 [File]、[Directory] 換成會記帳的
// 包裝，之後同步呼叫（`…Sync`）時記下第幾幀、哪個操作、哪個檔與堆疊；守門員
// 整個測試程序共用一個，前一段量測裡建立、存起來的檔案物件在後面的量測裡
// 也記得到。[FileStat.statSync]、[FileSystemEntity.typeSync] 這類靜態的同步
// 查詢也記。量完由 [recordFrames] 照每一幀記進 [FrameCost.syncIo]，動畫中
// （`moving && index > 0`）的才算違規（[expectWorkWithin]）。測試框架代替
// 平台讀素材（`rootBundle`）的同步讀檔不算：App 裡素材經平台通道非同步讀。
//
// 抓不到的：沒在任何一段量測的 zone 裡建立的檔案物件（測試開頭、量測之間
// 建好存成欄位的 `File`，量測開始前排好的計時器裡建的）、外掛
// （SharedPreferences、path_provider 在測試裡是假的，App 裡走平台通道）、
// 書源規則 JS 的檔案操作（測試環境沒有書源 isolate，App 裡不在主執行緒），
// 以及 `openSync` 拿到的檔案之後的每次讀寫（只記開檔那一次）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 一次同步讀寫檔：第幾幀（點下去那一下是 -1）、操作、路徑與呼叫的堆疊。
class SyncIoCall {
  const SyncIoCall(this.frame, this.operation, this.path, this.stack);

  final int frame;
  final String operation;
  final String path;
  final StackTrace stack;

  /// 測試框架代替平台讀素材（`rootBundle`）的同步讀檔；App 裡素材經平台
  /// 通道非同步讀，不在主執行緒，不算。量完分類時才看。
  bool get byTestAssets => stack.toString().contains(_testAssetChannel);

  static const _testAssetChannel = 'package:flutter_test/src/_binding_io.dart';

  /// 一行操作與路徑，加上堆疊裡 App 與測試程式的前幾層（框架與 dart:io 的
  /// 層省略）。
  String describe() {
    final lines = stack
        .toString()
        .split('\n')
        .where(
          (line) =>
              line.contains('package:night_reader/') ||
              (line.contains('/test/') &&
                  !line.contains('animation_io_guard.dart')),
        )
        .take(8)
        .map((line) => '      ${line.trim()}');
    return ['$operation ${_shortPath(path)}', ...lines].join('\n');
  }

  static String _shortPath(String path) {
    final normalized = path.replaceAll(r'\', '/');
    final parts = normalized.split('/');
    return parts.length <= 3
        ? normalized
        : '…/${parts.skip(parts.length - 3).join('/')}';
  }
}

/// 記下 zone 裡的同步讀寫檔。[frame] 是 null 時不記（量測自己存畫面這類
/// 不屬於任何一幀的工作）。
final class SyncIoGuard extends IOOverrides {
  SyncIoGuard._();

  /// 整個測試程序共用一個：前一段量測裡建立、存起來的檔案物件，在後面的
  /// 量測裡同步讀寫也記得到。
  static final _shared = SyncIoGuard._();

  /// 記到第幾幀；不在量測裡是 null，不記。
  int? frame;
  final calls = <SyncIoCall>[];

  /// 目前 zone 的守門員；不在量測裡是 null。
  static SyncIoGuard? get current => switch (IOOverrides.current) {
    final SyncIoGuard guard => guard,
    _ => null,
  };

  /// 在守門員的 zone 裡跑 [body]，開始時記成第 -1 幀（點下去那一下），結束
  /// 後不再記；已經在守門員的 zone 裡就直接跑。
  static Future<T> run<T>(Future<T> Function(SyncIoGuard guard) body) async {
    final existing = current;
    if (existing != null) return body(existing);
    final guard = _shared
      ..calls.clear()
      ..frame = -1;
    try {
      return await IOOverrides.runWithIOOverrides(() => body(guard), guard);
    } finally {
      guard.frame = null;
    }
  }

  /// 只記下堆疊，不在這裡轉成字：這是在量的幀裡面。
  void record(String operation, String path) {
    final at = frame;
    if (at == null) return;
    calls.add(SyncIoCall(at, operation, path, StackTrace.current));
  }

  @override
  File createFile(String path) => _GuardedFile(super.createFile(path), this);

  @override
  Directory createDirectory(String path) =>
      _GuardedDirectory(super.createDirectory(path), this);

  @override
  FileStat statSync(String path) {
    record('statSync', path);
    return super.statSync(path);
  }

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    record('typeSync', path);
    return super.fseGetTypeSync(path, followLinks);
  }

  @override
  bool fseIdenticalSync(String path1, String path2) {
    record('identicalSync', path1);
    return super.fseIdenticalSync(path1, path2);
  }
}

class _GuardedFile implements File {
  _GuardedFile(this._file, this._guard);

  final File _file;
  final SyncIoGuard _guard;

  T _sync<T>(String operation, T Function() call) {
    _guard.record(operation, _file.path);
    return call();
  }

  @override
  String get path => _file.path;
  @override
  Uri get uri => _file.uri;
  @override
  bool get isAbsolute => _file.isAbsolute;
  @override
  File get absolute => _file.absolute;
  @override
  Directory get parent => _file.parent;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) =>
      _file.create(recursive: recursive, exclusive: exclusive);
  @override
  void createSync({bool recursive = false, bool exclusive = false}) => _sync(
    'createSync',
    () => _file.createSync(recursive: recursive, exclusive: exclusive),
  );
  @override
  Future<File> rename(String newPath) => _file.rename(newPath);
  @override
  File renameSync(String newPath) =>
      _sync('renameSync', () => _file.renameSync(newPath));
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);
  @override
  void deleteSync({bool recursive = false}) =>
      _sync('deleteSync', () => _file.deleteSync(recursive: recursive));
  @override
  Future<File> copy(String newPath) => _file.copy(newPath);
  @override
  File copySync(String newPath) =>
      _sync('copySync', () => _file.copySync(newPath));
  @override
  Future<int> length() => _file.length();
  @override
  int lengthSync() => _sync('lengthSync', _file.lengthSync);
  @override
  Future<DateTime> lastAccessed() => _file.lastAccessed();
  @override
  DateTime lastAccessedSync() =>
      _sync('lastAccessedSync', _file.lastAccessedSync);
  @override
  Future<dynamic> setLastAccessed(DateTime time) => _file.setLastAccessed(time);
  @override
  void setLastAccessedSync(DateTime time) =>
      _sync('setLastAccessedSync', () => _file.setLastAccessedSync(time));
  @override
  Future<DateTime> lastModified() => _file.lastModified();
  @override
  DateTime lastModifiedSync() =>
      _sync('lastModifiedSync', _file.lastModifiedSync);
  @override
  Future<dynamic> setLastModified(DateTime time) => _file.setLastModified(time);
  @override
  void setLastModifiedSync(DateTime time) =>
      _sync('setLastModifiedSync', () => _file.setLastModifiedSync(time));
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _file.open(mode: mode);
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _sync('openSync', () => _file.openSync(mode: mode));
  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      _file.openRead(start, end);
  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _file.openWrite(mode: mode, encoding: encoding);
  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();
  @override
  Uint8List readAsBytesSync() =>
      _sync('readAsBytesSync', _file.readAsBytesSync);
  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);
  @override
  String readAsStringSync({Encoding encoding = utf8}) => _sync(
    'readAsStringSync',
    () => _file.readAsStringSync(encoding: encoding),
  );
  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) =>
      _file.readAsLines(encoding: encoding);
  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) =>
      _sync('readAsLinesSync', () => _file.readAsLinesSync(encoding: encoding));
  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => _file.writeAsBytes(bytes, mode: mode, flush: flush);
  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => _sync(
    'writeAsBytesSync',
    () => _file.writeAsBytesSync(bytes, mode: mode, flush: flush),
  );
  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _file.writeAsString(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );
  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _sync(
    'writeAsStringSync',
    () => _file.writeAsStringSync(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    ),
  );
  @override
  Future<bool> exists() => _file.exists();
  @override
  bool existsSync() => _sync('existsSync', _file.existsSync);
  @override
  Future<String> resolveSymbolicLinks() => _file.resolveSymbolicLinks();
  @override
  String resolveSymbolicLinksSync() =>
      _sync('resolveSymbolicLinksSync', _file.resolveSymbolicLinksSync);
  @override
  Future<FileStat> stat() => _file.stat();
  // 記在 [SyncIoGuard.statSync]：File.statSync 走 FileStat.statSync。
  @override
  FileStat statSync() => _file.statSync();
  @override
  Stream<FileSystemEvent> watch({
    int events = FileSystemEvent.all,
    bool recursive = false,
  }) => _file.watch(events: events, recursive: recursive);

  @override
  bool operator ==(Object other) =>
      other is _GuardedFile ? other._file == _file : other == _file;
  @override
  int get hashCode => _file.hashCode;
  @override
  String toString() => _file.toString();
}

class _GuardedDirectory implements Directory {
  _GuardedDirectory(this._directory, this._guard);

  final Directory _directory;
  final SyncIoGuard _guard;

  T _sync<T>(String operation, T Function() call) {
    _guard.record(operation, _directory.path);
    return call();
  }

  @override
  String get path => _directory.path;
  @override
  Uri get uri => _directory.uri;
  @override
  bool get isAbsolute => _directory.isAbsolute;
  @override
  Directory get absolute => _directory.absolute;
  @override
  Directory get parent => _directory.parent;

  @override
  Future<Directory> create({bool recursive = false}) =>
      _directory.create(recursive: recursive);
  @override
  void createSync({bool recursive = false}) =>
      _sync('createSync', () => _directory.createSync(recursive: recursive));
  @override
  Future<Directory> createTemp([String? prefix]) =>
      _directory.createTemp(prefix);
  @override
  Directory createTempSync([String? prefix]) =>
      _sync('createTempSync', () => _directory.createTempSync(prefix));
  @override
  Future<String> resolveSymbolicLinks() => _directory.resolveSymbolicLinks();
  @override
  String resolveSymbolicLinksSync() =>
      _sync('resolveSymbolicLinksSync', _directory.resolveSymbolicLinksSync);
  @override
  Future<Directory> rename(String newPath) => _directory.rename(newPath);
  @override
  Directory renameSync(String newPath) =>
      _sync('renameSync', () => _directory.renameSync(newPath));
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _directory.delete(recursive: recursive);
  @override
  void deleteSync({bool recursive = false}) =>
      _sync('deleteSync', () => _directory.deleteSync(recursive: recursive));
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _directory.list(recursive: recursive, followLinks: followLinks);
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => _sync(
    'listSync',
    () => _directory.listSync(recursive: recursive, followLinks: followLinks),
  );
  @override
  Future<bool> exists() => _directory.exists();
  @override
  bool existsSync() => _sync('existsSync', _directory.existsSync);
  @override
  Future<FileStat> stat() => _directory.stat();
  @override
  FileStat statSync() => _directory.statSync();
  @override
  Stream<FileSystemEvent> watch({
    int events = FileSystemEvent.all,
    bool recursive = false,
  }) => _directory.watch(events: events, recursive: recursive);

  @override
  bool operator ==(Object other) => other is _GuardedDirectory
      ? other._directory == _directory
      : other == _directory;
  @override
  int get hashCode => _directory.hashCode;
  @override
  String toString() => _directory.toString();
}

/// 明列放行的動畫中同步讀寫檔：`<測試名稱>／<摘要名稱>` →（路徑要符合的
/// 樣式，理由）。每一條都要有理由與對應的 `PLAN.md` 條目；修好就拿掉。
final Map<String, (RegExp, String)> syncIoExceptions = {};
