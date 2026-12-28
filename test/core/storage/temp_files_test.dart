import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/storage/temp_files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  final now = DateTime.now();
  const old = Duration(hours: 25);
  const fresh = Duration(hours: 23);

  setUp(() {
    root = Directory.systemTemp.createTempSync('night_reader_temp_files_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Directory folder(String path) =>
      Directory(p.join(root.path, path))..createSync(recursive: true);

  File file(String path, {Duration age = Duration.zero}) {
    final file = File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    file.setLastModifiedSync(now.subtract(age));
    return file;
  }

  test('名單內資料夾裡超過 24 小時的檔案刪掉，未滿的與資料夾本身留著', () async {
    final oldFile = file('file_picker/old.txt', age: old);
    final freshFile = file('file_picker/fresh.txt', age: fresh);
    final oldExport = file('exports/old.zip', age: old);
    final oldUnzipped = file('source_files/ArchiveTemp/old.txt', age: old);
    final oldDraft = file('source_file_drafts/old.txt', age: old);
    final oldMines = file('mine_words/old', age: old);

    await TempFiles.sweep(root: root, now: now);

    expect(oldFile.existsSync(), isFalse);
    expect(oldExport.existsSync(), isFalse);
    expect(oldUnzipped.existsSync(), isFalse);
    expect(oldDraft.existsSync(), isFalse);
    expect(oldMines.existsSync(), isFalse);
    expect(freshFile.existsSync(), isTrue);
    expect(Directory(p.join(root.path, 'file_picker')).existsSync(), isTrue);
    expect(Directory(p.join(root.path, 'exports')).existsSync(), isTrue);
  });

  test('啟動補清中斷的本地書同步，未滿一天的暫存與原檔照留', () async {
    final packed = file('local_book_sync/upload_old.txt.gz', age: old);
    final partial = file('local_book_sync/download_old.epub.part', age: old);
    final recent = file('local_book_sync/download_new.txt', age: fresh);
    final original = file('InkpageBooks/book.txt', age: old);

    await TempFiles.sweep(root: root, now: now);

    expect(packed.existsSync(), isFalse);
    expect(partial.existsSync(), isFalse);
    expect(recent.existsSync(), isTrue);
    expect(original.existsSync(), isTrue);
  });

  test('同步進行時只掃其他暫存，失敗收尾後下一次才清同步檔', () async {
    final packed = file('local_book_sync/upload_old.txt.gz', age: old);
    final comic = file('comic_sync/download.cbz.part', age: old);
    final other = file('exports/old.zip', age: old);

    await expectLater(
      TempFiles.withLocalBookSync(() async {
        await TempFiles.sweep(root: root, now: now);
        expect(packed.existsSync(), isTrue);
        expect(comic.existsSync(), isTrue);
        expect(other.existsSync(), isFalse);
        throw const FileSystemException('中斷');
      }),
      throwsA(isA<FileSystemException>()),
    );

    await TempFiles.sweep(root: root, now: now);
    expect(packed.existsSync(), isFalse);
    expect(comic.existsSync(), isFalse);
  });

  test('啟動補清不沿著暫存目錄與上一層的捷徑刪檔', () async {
    final outside = file('other/ArchiveTemp/outside', age: old);
    final target = p.join(root.path, 'other');
    Link(p.join(root.path, 'source_files')).createSync(target);
    Link(p.join(root.path, 'exports')).createSync(target);
    final oldFile = file('comic_import/old.cbz', age: old);
    Link(p.join(root.path, 'comic_import', 'link')).createSync(outside.path);

    await TempFiles.sweep(root: root, now: now.add(old));

    expect(oldFile.existsSync(), isFalse);
    expect(outside.readAsStringSync(), 'x');
  }, skip: Platform.isWindows);

  test('子資料夾整個看最新的修改時間：裡面還有新檔就留著，都舊了才刪', () async {
    final keep = folder('comic_sync/fingerprint');
    file('comic_sync/fingerprint/old.cbz', age: old);
    final recent = file('comic_sync/fingerprint/new.cbz', age: fresh);

    await TempFiles.sweep(root: root, now: now);

    expect(keep.existsSync(), isTrue);
    expect(recent.existsSync(), isTrue);

    // 資料夾自己的修改時間是建立時；把 now 往後推就變成舊資料夾。
    final older = folder('comic_import/1');
    file('comic_import/1/1.cbz');

    await TempFiles.sweep(root: root, now: now.add(old));

    expect(older.existsSync(), isFalse);
    expect(Directory(p.join(root.path, 'comic_import')).existsSync(), isTrue);
  });

  test('名單外的資料夾與書源寫的零散檔完全不動', () async {
    final image = file('libCachedImageData/cover.jpg', age: old);
    final update = file('updates/night-reader.apk', age: old);
    final plugin = file('image_picker/image.jpg', age: old);
    final ruleFile = file('source_files/0123456789abcdef.txt', age: old);
    final imageDir = folder('libCachedImageData/old-folder');

    await TempFiles.sweep(root: root, now: now);

    expect(image.existsSync(), isTrue);
    expect(update.existsSync(), isTrue);
    expect(plugin.existsSync(), isTrue);
    expect(ruleFile.existsSync(), isTrue);
    expect(imageDir.existsSync(), isTrue);
  });

  test('名單內的資料夾不存在時不出錯', () async {
    await TempFiles.sweep(root: root, now: now);

    expect(root.existsSync(), isTrue);
  });
}
