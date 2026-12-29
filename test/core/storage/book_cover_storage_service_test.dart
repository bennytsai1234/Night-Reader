import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';

import '../../support/picture_bytes.dart';
import '../../features/comic_reader/comic_test_pages.dart' show tinyGif;

void main() {
  final covers = BookCoverStorageService();
  late Book book;
  late String old;
  late File picked;

  setUp(() async {
    final dir = await AppStoragePaths.temporaryDir();
    final first = File.fromUri(dir.uri.resolve('old.png'));
    await first.writeAsBytes(await solidPng(2, 2));
    old = first.uri.toString();
    picked = File.fromUri(dir.uri.resolve('new.png'));
    await picked.writeAsBytes(await solidPng(3, 3));
    book = Book(
      bookUrl: 'https://s.example/1',
      origin: 'https://s.example',
      name: '書',
    );
  });

  test('來自同步或還原的自訂圖沒有配對，畫面和播放控制都不能帶書源', () {
    const url = 'https://sample.example/image.jpg';
    book
      ..coverUrl = old
      ..customCoverUrl = url;
    expect(book.displayCover, (url: url, origin: ''));
    book.customCoverUrl = '@js:computed';
    expect(book.displayCover, (url: old, origin: book.origin));
    book.customCoverUrl = picked.uri.toString();
    expect(book.displayCover, (url: old, origin: book.origin));
  });

  test('來源沒變時，書源和自訂封面都會存到手機', () async {
    book.coverUrl = old;
    await covers.ensureDisplayCoverStored(book);
    book.customCoverUrl = picked.uri.toString();
    await covers.ensureDisplayCoverStored(book);

    expect(
      await File(book.coverLocalPath!).readAsBytes(),
      await File.fromUri(Uri.parse(old)).readAsBytes(),
    );
    expect(
      await File(book.customCoverLocalPath!).readAsBytes(),
      await picked.readAsBytes(),
    );
  });

  test('同一個檔案換了內容就另存，原檔不先覆寫', () async {
    book.customCoverUrl = picked.uri.toString();
    await covers.ensureDisplayCoverStored(book);
    final previous = File(book.customCoverLocalPath!);
    final original = await previous.readAsBytes();
    final changed = await solidPng(4, 4);
    expect(changed, isNot(original));
    await picked.writeAsBytes(changed);

    await covers.ensureDisplayCoverStored(book);
    expect(await File(book.customCoverLocalPath!).readAsBytes(), changed);
    expect(await previous.readAsBytes(), original);
  });

  test('本機圖壞掉，即使跟正確圖片一樣大也要補回正確內容', () async {
    book.coverUrl = picked.uri.toString();
    await covers.ensureDisplayCoverStored(book);
    final original = await picked.readAsBytes();
    final damaged = File(book.coverLocalPath!);
    await damaged.writeAsBytes(List.filled(original.length, 0));

    await covers.ensureDisplayCoverStored(book);
    expect(await File(book.coverLocalPath!).readAsBytes(), original);
  });

  test('自動補存跳過詳情放不下的動圖，小張的動圖仍照原圖保存', () async {
    book.coverUrl = picked.uri.toString();
    final small = tinyGif(100, 140, frames: 2);
    await picked.writeAsBytes(small);
    await covers.ensureDisplayCoverStored(book);
    final path = book.coverLocalPath!;
    expect(await File(path).readAsBytes(), small);
    await picked.writeAsBytes(tinyGif(900, 1200, frames: 2));
    await covers.ensureDisplayCoverStored(book);
    expect(book.coverLocalPath, path);
    expect(await File(path).readAsBytes(), small);
  });

  test('自動存書源圖遇到壞內容時沿用原檔', () async {
    book.coverUrl = picked.uri.toString();
    await covers.ensureDisplayCoverStored(book);
    final original = await picked.readAsBytes();
    final path = book.coverLocalPath!;
    await picked.writeAsString('not an image');

    await covers.ensureDisplayCoverStored(book);
    expect(book.coverLocalPath, path);
    expect(await File(path).readAsBytes(), original);
  });

  test('換了自訂封面，較晚存好的舊圖不蓋掉新圖', () async {
    book.customCoverUrl = old;
    final pending = covers.ensureDisplayCoverStored(book);
    // 詳情頁把讀者選好的封面寫回同一本書，這時舊圖還沒讀完。
    book
      ..customCoverUrl = picked.uri.toString()
      ..customCoverLocalPath = picked.path;
    await pending;

    expect(book.getDisplayCover(), 'local://${picked.path}');
  });

  test('恢復預設封面後，較晚存好的自訂封面不再出現', () async {
    book
      ..coverUrl = picked.uri.toString()
      ..customCoverUrl = old;
    final pending = covers.ensureDisplayCoverStored(book);
    book.customCoverUrl = '';
    await pending;

    expect(book.getDisplayCover(), book.coverUrl);
  });

  test('書源的封面網址變了，較晚存好的舊圖不再顯示', () async {
    book.coverUrl = old;
    final pending = covers.ensureDisplayCoverStored(book);
    book.coverUrl = picked.uri.toString();
    await pending;

    expect(book.getDisplayCover(), picked.uri.toString());
  });
}
