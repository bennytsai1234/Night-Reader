// 佇列裡每本書的類別一次查完，和一本一本查的結果一樣。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/download_task.dart';

void main() {
  test('照書現在的類別；書已經不在、不在佇列裡的不列', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // 小說、有聲、漫畫，混著其他旗標的，與認不得的。
    const types = [0, 1, 2, 3, 8, 32, 64, 1024 + 32, 1024 + 64, 128];
    final books = [
      for (final type in types)
        Book(
          bookUrl: 'https://kinds.example/$type',
          name: '書$type',
          origin: 'https://kinds.example',
          type: type,
          isInBookshelf: true,
        ),
    ];
    for (final book in books) {
      await db.bookDao.upsert(book);
    }
    final gone = Book(bookUrl: 'https://kinds.example/gone', name: '不在了');
    for (final book in [...books.skip(1), gone]) {
      await db.downloadDao.upsert(
        DownloadTask(bookUrl: book.bookUrl, bookName: book.name),
      );
    }
    final kinds = await db.downloadDao.kindsOfTasks();
    expect(kinds, {
      for (final book in books.skip(1)) book.bookUrl: book.bookKind,
    });
    expect(kinds.values.toSet(), hasLength(greaterThan(1)));
  });
}
