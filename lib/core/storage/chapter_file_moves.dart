import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:path/path.dart' as p;

import '../comic/comic_chapter_files.dart';
import '../database/app_database.dart';
import '../diagnostics/app_log_service.dart';
import '../models/book/book.dart';
import '../models/download_task.dart';
import 'book_chapter_files.dart';
import 'books_in_use.dart';

/// 目錄和檔案在不同地方，不能一起回滾。交易中只登記確定改址的章，
/// 讀取立刻沿用原檔。交易成功且沒有人用舊檔時才改名，中斷後接著做。
class ChapterFileMoves {
  ChapterFileMoves(this.db);
  final AppDatabase db;

  Future<Map<String, String>> _moves(Book book) async {
    final rows = await db
        .customSelect(
          'SELECT old_url, new_url FROM chapter_file_moves WHERE origin = ? AND book_url = ?',
          variables: [
            Variable.withString(book.origin),
            Variable.withString(book.bookUrl),
          ],
        )
        .get();
    return {
      for (final row in rows)
        row.read<String>('old_url'): row.read<String>('new_url'),
    };
  }

  /// 已經換過網址、檔名還沒換的，直接接到最新的網址。被網站重新使用的
  /// 舊網址回到目錄時，舊檔仍留在該處，不再移走。
  Future<void> record(
    Book book,
    Map<String, String> moved,
    Set<String> live, {
    required Map<String, String> redirects,
  }) async {
    final pending = await _moves(book);
    final next = <String, String>{};
    for (final entry in pending.entries) {
      final destination = redirects[entry.value] ?? entry.value;
      if (!live.contains(entry.key) && live.contains(destination)) {
        next[entry.key] = destination;
      }
    }
    for (final entry in moved.entries) {
      if (!live.contains(entry.key)) {
        next[entry.key] = entry.value;
      }
    }
    if (pending.isEmpty && next.isEmpty) return;
    await db.batch((batch) {
      batch.customStatement(
        'DELETE FROM chapter_file_moves WHERE origin = ? AND book_url = ?',
        [book.origin, book.bookUrl],
      );
      for (final entry in next.entries) {
        batch.customStatement(
          'INSERT INTO chapter_file_moves(origin, book_url, old_url, new_url) VALUES (?, ?, ?, ?)',
          [book.origin, book.bookUrl, entry.key, entry.value],
        );
      }
    });
  }

  Future<Iterable<String>> previousNames(Book book, String url) async {
    final rows = await db
        .customSelect(
          'SELECT old_url FROM chapter_file_moves WHERE origin = ? AND book_url = ? AND new_url = ?',
          variables: [
            Variable.withString(book.origin),
            Variable.withString(book.bookUrl),
            Variable.withString(url),
          ],
        )
        .get();
    return rows.map(
      (row) => BookChapterFiles.baseNameForUrl(row.read<String>('old_url')),
    );
  }

  Future<void> resolve(Book book, Map<String, File> files) async {
    for (final move in (await _moves(book)).entries) {
      final from = BookChapterFiles.baseNameForUrl(move.key);
      final to = BookChapterFiles.baseNameForUrl(move.value);
      final old = files.remove(from);
      if (old != null) files[to] = await preferred(old, files[to]);
    }
  }

  Future<void> sweep() async {
    final rows = await db
        .customSelect(
          'SELECT DISTINCT book_url, origin FROM chapter_file_moves',
        )
        .get();
    for (final row in rows) {
      final url = row.read<String>('book_url');
      final origin = row.read<String>('origin');
      final book = await db.bookDao.getByUrl(url);
      if (book == null || book.origin != origin) {
        await db.customStatement(
          "DELETE FROM chapter_file_moves WHERE origin = ? AND book_url = ? AND NOT EXISTS (SELECT 1 FROM books WHERE coalesce(origin, '') = ? AND bookUrl = ?)",
          [origin, url, origin, url],
        );
      } else {
        await finish(book);
      }
    }
  }

  /// 讀取或下載中的書下次再換。改名是同一個目錄裡的檔名變更，既不用再
  /// 下載也不用先複製大型音訊。如果新的一份已經下載好，只清舊的那份。
  Future<void> finish(Book book) async {
    final url = book.bookUrl;
    if (BooksInUse.bookUrls.contains(url)) return;
    final moves = await _moves(book);
    if (moves.isEmpty) return;
    final dir = Directory(await BookChapterFiles.dirFor(book));
    for (final folder in [dir.parent.parent, dir.parent, dir]) {
      if (await FileSystemEntity.isLink(folder.path)) return;
    }
    final files = await BookChapterFiles.filesOnDisk(book);
    for (final move in moves.entries) {
      if (BooksInUse.bookUrls.contains(url)) return;
      final from = BookChapterFiles.baseNameForUrl(move.key);
      final to = BookChapterFiles.baseNameForUrl(move.value);
      final old = files[from];
      final target = files[to];
      try {
        final oldStamp = await old?.stat();
        final stamp = await target?.stat();
        if (old != null &&
            target != null &&
            !(await _compare(old, target)).duplicate) {
          continue;
        }
        final completed = await db.transaction(() async {
          // 沒有書源的書存成 NULL，這裡記成空字串。
          final pending = await db
              .customSelect(
                '''
            SELECT 1 FROM chapter_file_moves m
            JOIN books b ON b.bookUrl = m.book_url AND coalesce(b.origin, '') = m.origin
            WHERE m.origin = ? AND m.book_url = ? AND m.old_url = ? AND m.new_url = ?
              AND NOT EXISTS (SELECT 1 FROM download_tasks WHERE bookUrl = m.book_url AND status = ?)
          ''',
                variables: [
                  Variable.withString(book.origin),
                  Variable.withString(url),
                  Variable.withString(move.key),
                  Variable.withString(move.value),
                  Variable.withInt(DownloadTask.statusDownloading),
                ],
              )
              .getSingleOrNull();
          if (pending == null || BooksInUse.bookUrls.contains(url)) {
            return false;
          }
          final current = await db.chapterDao.getByUrl(url, move.value);
          final prior = await db.chapterDao.getByUrl(url, move.key);
          if (old != null &&
              current != null &&
              prior == null &&
              await old.exists()) {
            if (current.isSkippedWhenReading ||
                BooksInUse.bookUrls.contains(url)) {
              return false;
            }
            final dest = p.join(dir.path, '$to${p.extension(old.path)}');
            if (oldStamp == null || !await _unchanged(old, oldStamp)) {
              return false;
            }
            if (target != null && stamp != null) {
              if (!await _unchanged(target, stamp)) {
                return false;
              }
              await old.delete();
            } else if (await FileSystemEntity.type(dest, followLinks: false) ==
                FileSystemEntityType.notFound) {
              files[to] = await old.rename(dest);
            } else {
              return false;
            }
          }
          await db.customStatement(
            'DELETE FROM chapter_file_moves WHERE origin = ? AND book_url = ? AND old_url = ?',
            [book.origin, url, move.key],
          );
          return true;
        });
        if (!completed) return;
      } on FileSystemException catch (error, stack) {
        AppLog.e('更新章節檔名失敗，下次接續', error: error, stackTrace: stack);
      }
    }
  }

  Future<bool> _unchanged(File file, FileStat stamp) async {
    final now = await file.stat();
    return now.type == FileSystemEntityType.file &&
        now.size == stamp.size &&
        now.modified == stamp.modified &&
        now.changed == stamp.changed &&
        !await FileSystemEntity.isLink(file.path);
  }

  /// 開漫畫與列整本已下載的章節使用同一份判斷，待整理時也能讀舊檔。
  Future<File> preferred(File old, File? target) async {
    if (target == null) return old;
    try {
      // 檔案大小無法證明新音訊播得到最後。沿用原檔，等背景整理確認
      // 兩份完全相同才換檔，按下播放時也不必先把兩集讀一遍。
      if (p.extension(target.path) != '.cbz') {
        return await old.length() == 0 ? target : old;
      }
      return (await _compare(old, target)).readable;
    } on FileSystemException {
      return await old.exists() ? old : target;
    }
  }

  /// 新檔只有檔頭或只有第一張可讀，不能據此刪掉舊檔。整份相同才能去重，
  /// 漫畫重新壓縮時則逐頁核對原來每張圖都還在。內容不同時保留兩份。
  Future<({File readable, bool duplicate})> _compare(
    File old,
    File target,
  ) async {
    final size = await target.length();
    final previousSize = await old.length();
    if (size == previousSize &&
        size != 0 &&
        await sha256.bind(old.openRead()).single ==
            await sha256.bind(target.openRead()).single) {
      return (readable: target, duplicate: true);
    }
    if (p.extension(target.path) != '.cbz') {
      return (readable: previousSize == 0 ? target : old, duplicate: false);
    }
    final current = await ComicChapterFiles.verifiedPages(target.path);
    if (current == null) return (readable: old, duplicate: false);
    final previous = await ComicChapterFiles.verifiedPages(old.path);
    if (previous == null) return (readable: target, duplicate: false);
    final complete =
        current.length >= previous.length &&
        previous.indexed.every((item) => current[item.$1] == item.$2);
    return (readable: complete ? target : old, duplicate: complete);
  }
}
