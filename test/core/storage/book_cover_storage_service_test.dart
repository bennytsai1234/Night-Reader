import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';

void main() {
  final covers = BookCoverStorageService();
  late Book book;
  late String old;
  late File picked;

  setUp(() async {
    final dir = await AppStoragePaths.temporaryDir();
    final first = File.fromUri(dir.uri.resolve('old.png'));
    await first.writeAsBytes([1]);
    old = first.uri.toString();
    picked = File.fromUri(dir.uri.resolve('new.png'));
    await picked.writeAsBytes([2]);
    book = Book(
      bookUrl: 'https://s.example/1',
      origin: 'https://s.example',
      name: '書',
    );
  });

  test('來源沒變時，書源和自訂封面都會存到手機', () async {
    book.coverUrl = old;
    await covers.ensureDisplayCoverStored(book);
    book.customCoverUrl = picked.uri.toString();
    await covers.ensureDisplayCoverStored(book);

    expect(await File(book.coverLocalPath!).readAsBytes(), [1]);
    expect(await File(book.customCoverLocalPath!).readAsBytes(), [2]);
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
