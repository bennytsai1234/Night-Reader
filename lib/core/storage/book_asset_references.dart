import 'dart:io';

import 'package:path/path.dart' as p;

import '../database/dao/book_dao.dart';
import '../models/book/book.dart';
import 'book_storage_key.dart';

/// 書搬家或換源後，封面仍可能指到原本的資料夾。分組也能共用封面。
class BookAssetReferences {
  final paths = <String>{};
  final keys = <String>{};
  BookAssetReferences._();

  static Future<BookAssetReferences> read(BookDao books) async {
    final result = BookAssetReferences._();
    final db = books.appDatabase;
    // 不載入書的簡介、目錄與其他大型欄位。
    final rows = await db.customSelect('''
      SELECT bookUrl, origin, coverLocalPath, customCoverLocalPath,
        coverUrl, customCoverUrl FROM books
    ''').get();
    for (final row in rows) {
      result.keys.add(
        bookStorageKey(
          Book(
            bookUrl: row.read<String>('bookUrl'),
            // 沒有書源的書存成 NULL。
            origin: row.readNullable<String>('origin') ?? '',
          ),
        ),
      );
      result._add(row.readNullable<String>('coverLocalPath'));
      result._add(row.readNullable<String>('customCoverLocalPath'));
      result._add(row.readNullable<String>('coverUrl'));
      result._add(row.readNullable<String>('customCoverUrl'));
    }
    for (final row
        in await db
            .customSelect(
              'SELECT coverPath FROM book_groups WHERE coverPath IS NOT NULL',
            )
            .get()) {
      result._add(row.read<String>('coverPath'));
    }
    return result;
  }

  void _add(String? value) {
    if (value == null || value.isEmpty) return;
    if (value.startsWith('local://')) {
      value = value.substring('local://'.length);
    }
    if (value.startsWith('file:')) {
      try {
        value = Uri.parse(value).toFilePath();
      } on FormatException {
        return;
      } on UnsupportedError {
        return;
      }
    }
    if (p.isAbsolute(value)) paths.add(p.canonicalize(value));
  }

  bool uses(Directory directory) =>
      keys.contains(p.basename(directory.path)) ||
      paths.any((path) => p.isWithin(directory.path, path));
}
