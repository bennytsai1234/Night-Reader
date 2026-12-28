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
      if (old != null) files.putIfAbsent(to, () => old);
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
          'DELETE FROM chapter_file_moves WHERE origin = ? AND book_url = ? AND NOT EXISTS (SELECT 1 FROM books WHERE origin = ? AND bookUrl = ?)',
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
        final stamp = await target?.stat();
        if (old != null && target != null && !await _verified(old, target)) {
          continue;
        }
        final completed = await db.transaction(() async {
          final pending = await db
              .customSelect(
                '''
            SELECT 1 FROM chapter_file_moves m
            JOIN books b ON b.bookUrl = m.book_url AND b.origin = m.origin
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
            if (target != null && stamp != null) {
              final now = await target.stat();
              if (now.type != FileSystemEntityType.file ||
                  now.size != stamp.size ||
                  now.modified != stamp.modified) {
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

  /// 完整檔名是下載成功後才改的。新檔若受損，只在兩份內容確實一樣時
  /// 去掉重複的那一份。大檔逐段核對，不整份讀入。
  Future<bool> _verified(File old, File target) async {
    final size = await target.length();
    if (size == 0) return false;
    if (p.extension(target.path) == '.cbz') {
      try {
        final contents = await ComicChapterFiles.open(target.path);
        if (contents.pages.isNotEmpty) {
          final page = await contents.read(contents.pages.first.name);
          if (page != null && page.isNotEmpty) return true;
        }
      } on FileSystemException {
        rethrow;
      } catch (_) {
        // 壞掉的壓縮檔不能取代原本可用的檔案。
      }
    } else if (size >= 16) {
      final head = await target
          .openRead(0, 16)
          .fold<List<int>>([], (bytes, part) => bytes..addAll(part));
      final signature = String.fromCharCodes(head);
      if (signature.startsWith('ID3') ||
          signature.startsWith('OggS') ||
          signature.startsWith('fLaC') ||
          signature.startsWith('RIFF') ||
          signature.startsWith('ftyp', 4) ||
          head.first == 0xff && head[1] & 0xe0 == 0xe0) {
        return true;
      }
    }
    if (size != await old.length()) return false;
    return await sha256.bind(old.openRead()).single ==
        await sha256.bind(target.openRead()).single;
  }
}
