import 'package:drift/drift.dart' show TableUpdate, UpdateKind;
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';

import 'sync_kind.dart';
import 'sync_records.dart';

/// 閱讀進度的同步：書架上一本書一筆，用書名加作者對上另一台的同一本書，
/// 兩台用不同書源也對得上；本地書用原檔指紋對上，檔名不同也對得上。記第幾
/// 章第幾個字，螢幕大小不同也落在同一個字（ADR 0039）。書不在書架上就留在
/// 雲端；閱讀器開著的書由閱讀器自己跳。
class ProgressSync extends SyncKind {
  ProgressSync({
    required this.bookDao,
    required this.chapterDao,
    bool Function(String key)? isOpen,
    this._run = runLocalBookWorkInBackground,
    this._chaptersCurrent,
    this._repeatedTitles,
  }) : _isOpen = isOpen ?? _never;

  static const String kind = 'progress';

  /// 給了的話，目錄沒換過的書不重問章名重不重複。
  final RepeatedTitles? _repeatedTitles;

  final BookDao bookDao;
  final ChapterDao chapterDao;
  final bool Function(String key) _isOpen;

  /// 補算本地書指紋交給誰跑（[fillLocalBookFingerprints]）。
  final LocalBookWorkRunner _run;

  /// 這本書的目錄是不是照現在的規則切的；沒給時照
  /// [LocalBookService.txtChaptersCurrent]。
  final Future<bool> Function(Book book)? _chaptersCurrent;

  /// 本地 TXT 的目錄還是舊版分章規則切的，要等開書重新分章
  /// （[LocalBookService.ensureTxtChapters]）：這時套用雲端的進度會照舊目錄
  /// 找章，落到別章。其他書都算是。
  Future<bool> _currentChapters(Book book) async {
    if (!book.isLocal ||
        localBookExtensionFromPath(LocalBookService.filePathOf(book)) !=
            'txt') {
      return true;
    }
    if (_chaptersCurrent case final check?) return check(book);
    return LocalBookService().txtChaptersCurrent(
      book,
      await chapterDao.getByBook(book.bookUrl),
    );
  }

  static bool _never(String key) => false;

  @override
  String get name => kind;

  @override
  bool get hasOwnTime => true;

  /// 書從書架移除由書架的同步負責，進度留在雲端。
  @override
  bool get syncsDeletion => false;

  /// 兩台共通的身分：本地書是原檔指紋，其他是書名加作者。還沒算出指紋的
  /// 本地書（原檔不見了）照書名加作者。
  static String keyOf(Book book) => switch (book.fileFingerprint) {
    final print? when book.isLocal => 'local:$print',
    _ => nameKeyOf(book),
  };

  /// 書名加作者；書架同步、書籤與標註都照它認書。
  /// 漫畫、有聲的書名帶類別前綴（`recordName`），和同名的小說是不同的書
  /// （ADR 0053）；小說的鍵照舊。
  static String nameKeyOf(Book book) => '${book.recordName}\t${book.author}';

  @override
  Future<Map<String, SyncRecord>> local() async {
    final books = await shelfBooks();
    final records = {
      for (final MapEntry(:key, value: book) in books.entries)
        key: await _positionOn(book, chapterDao),
    };
    // 章名重不重複照現在的目錄，不沿用上次同步記的：目錄更新後才多出同名的
    // 章時，位置沒動也要記，另一台才到得了對的那一章。
    final titles = {
      for (final MapEntry(:key, value: book) in books.entries)
        book.bookUrl: ?_titleToCheck(records[key]!),
    };
    final repeated = _repeatedTitles == null
        ? await chapterDao.booksWithRepeatedTitle(titles)
        : await _repeatedTitles.among(titles, chapterDao);
    return {
      for (final MapEntry(:key, value: record) in records.entries)
        key: repeated.contains(books[key]!.bookUrl)
            ? _withRepeatedTitle(record)
            : record,
    };
  }

  /// [recordOf] 的這台版本：讀這本書的目錄，補上本地漫畫那一話的章指紋與
  /// 章名是否重複（[markRepeatedTitle]）。
  static Future<SyncRecord> recordOn(Book book, ChapterDao chapterDao) async =>
      markRepeatedTitle(
        await _positionOn(book, chapterDao),
        book.bookUrl,
        chapterDao,
      );

  static Future<SyncRecord> _positionOn(
    Book book,
    ChapterDao chapterDao,
  ) async {
    final ids = await chapterIdsOf(book, chapterDao) ?? const <String>[];
    return recordOf(book, chapterId: chapterIdOf(book, ids));
  }

  /// 讀到的章名在這本書（[bookUrl]）的目錄裡不只一章時，[record] 記下
  /// `titleRepeats`：同名的章（兩卷各有「第一章」、好幾個「番外」）只看章名
  /// 認不出是哪一章，[fingerprintOf] 要連章節序號一起看。章名不重複的照舊，
  /// 和舊版送的一樣。
  static Future<SyncRecord> markRepeatedTitle(
    SyncRecord record,
    String bookUrl,
    ChapterDao chapterDao,
  ) async {
    final title = _titleToCheck(record);
    return title != null && await chapterDao.titleRepeats(bookUrl, title)
        ? _withRepeatedTitle(record)
        : record;
  }

  /// 要查目錄裡有沒有同名章的章名；不用查的是 null。
  static String? _titleToCheck(SyncRecord record) {
    if (record.deleted || record.data['titleRepeats'] == true) return null;
    final title = record.data['chapterTitle'];
    return title is String && title.trim().isNotEmpty ? title : null;
  }

  static SyncRecord _withRepeatedTitle(SyncRecord record) => SyncRecord(
    time: record.time,
    data: {...record.data, 'titleRepeats': true},
  );

  /// 本地漫畫讀到的那一話的章指紋：兩台的章名、排序可以不同，同一話的
  /// 指紋一樣（ADR 0052）。[ids] 是這本的 [chapterIdsOf]；其他書是 null。
  static String? chapterIdOf(Book book, List<String> ids) {
    if (!book.isLocal || book.bookKind != BookSourceKind.comic) return null;
    if (ids.isEmpty) return null;
    return ids[book.chapterIndex.clamp(0, ids.length - 1)];
  }

  /// 上次同步的紀錄還是不是這台現在這一本的：書不在書架上、或位置移動的
  /// 時間比上次同步時記的早，就不是。
  ///
  /// 同一本書同步過之後，位置移動的時間不會比紀錄早：上傳時紀錄記的就是
  /// 它，套用雲端時它改成雲端那筆的時間，之後翻頁只會更晚。比紀錄早，是
  /// 這個鍵底下換了一本：移出書架又加回來的新一本（從沒移動過，時間 0），
  /// 或同一本書有兩個書源、最近讀的那本移出了，換成另一本。沿用舊紀錄的話，
  /// 比對會把換上來的這本當成這台改過、雲端沒變，蓋掉雲端留著的進度；
  /// 不沿用就照從沒同步過比時間，雲端的較新就接上。雲端那筆照舊留著，
  /// 給之後加回來的時候用。
  static bool baseHolds(SyncRecord? local, SyncBaseEntry base) =>
      local != null && local.time >= base.time;

  @override
  Future<Map<String, SyncRecord>> reconcile(
    Map<String, SyncRecord> local,
    Map<String, SyncRecord> remote,
    Map<String, SyncBaseEntry> base,
  ) async {
    base.removeWhere((key, entry) => !baseHolds(local[key], entry));
    return local;
  }

  @override
  SyncFingerprint get fingerprint => fingerprintOf;

  @override
  bool canApply(String key, SyncRecord? local) =>
      local != null && !_isOpen(key);

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final books = await shelfBooks();
    final applied = <String, SyncRecord>{};
    for (final MapEntry(:key, value: record) in remote.entries) {
      // 查書架的這段時間剛被打開的，留給閱讀器。閱讀器拿著的本地書可能是
      // 補算指紋之前讀的，用書名加作者登記開著，兩個鍵都看。
      if (record.deleted || _isOpen(key)) continue;
      if (books[key] case final book? when !_isOpen(nameKeyOf(book))) {
        // 雲端比較新，但讀到的位置在這台前面或一樣：另一台可能刻意往回
        // 讀，不把這台拉回去（使用者 2026-11-26）。雲端那筆留著，下次再比。
        if (!await isAheadOn(book, record)) continue;
        // 還沒重新分章的 TXT 這次不套、不記成同步過，留給開書時那一次。
        if (!await _currentChapters(book)) continue;
        // 比對與讀目錄的這段時間剛被打開的，同樣留給閱讀器：寫入前再看一次。
        final written = await _applyTo(
          book,
          record,
          unless: () => _isOpen(key) || _isOpen(nameKeyOf(book)),
        );
        if (written != null) applied[key] = written;
      }
    }
    // 書卡的進度線與書架的順序跟著換。
    if (applied.isNotEmpty) AppEventBus().fire(AppEventBus.upBookshelf);
    return applied;
  }

  /// 時間用「位置最後移動的時間」，不用最近閱讀時間：開書沒翻頁也會更新
  /// 後者，拿它比新舊，沒動過的這台會蓋掉別台真的讀過的進度。
  /// [chapterId] 是本地漫畫那一話的章指紋（[chapterIdOf]）。`tocReversed`
  /// 是章節序號照的目錄方向（反轉目錄，ADR 0085）。
  static SyncRecord recordOf(Book book, {String? chapterId}) => SyncRecord(
    time: book.progressTime,
    data: {
      'chapterIndex': book.chapterIndex,
      'charOffset': book.charOffset,
      'chapterTitle': book.durChapterTitle ?? '',
      'chapterId': ?chapterId,
      'tocReversed': book.getReverseToc(),
    },
  );

  /// 進度的內容是「哪一章（章名）的第幾個字」。章節序號只是這台目錄裡的
  /// 座標：書源在前面插一章、序號跟著變，讀到的地方沒變，不算改過；沒有
  /// 章名、或章名在目錄裡不只一章（`titleRepeats`，[markRepeatedTitle]）時
  /// 才看序號：從第一卷的「第一章」讀到第二卷的「第一章」，章名和字的位置
  /// 都沒變，只有序號看得出移動了（和 `BookDao.updateProgress` 算不算移動
  /// 一致）。目錄反轉了的也算進去：同名的章（好幾個「番外」）要靠方向和序號
  /// 分，切了反轉目錄一定送出（ADR 0085）；沒反轉的和舊版的一樣。
  static String fingerprintOf(SyncRecord record) {
    if (record.deleted) return record.fingerprint;
    // 本地漫畫照章指紋：兩台的章名可以不同。
    final id = record.data['chapterId'];
    if (id is String && id.isNotEmpty) {
      return SyncRecord.fingerprintOf({
        'chapterId': id,
        'charOffset': record.data['charOffset'],
      });
    }
    final title = record.data['chapterTitle'];
    final hasTitle = title is String && title.trim().isNotEmpty;
    final repeats = record.data['titleRepeats'] == true;
    return SyncRecord.fingerprintOf({
      if (hasTitle) 'chapterTitle': title.trim(),
      if (!hasTitle || repeats) 'chapterIndex': record.data['chapterIndex'],
      if (record.data['tocReversed'] == true) 'tocReversed': true,
      'charOffset': record.data['charOffset'],
    });
  }

  /// 本地漫畫每一話的章指紋（目錄的網址，ADR 0052）；其他書是 null。
  static Future<List<String>?> chapterIdsOf(
    Book book,
    ChapterDao chapterDao,
  ) async => book.isLocal && book.bookKind == BookSourceKind.comic
      ? await chapterDao.urlsByBook(book.bookUrl)
      : null;

  /// 雲端那筆 [remote] 是否在 [book] 讀到的地方之後（閱讀順序）：章在後面，
  /// 或同一章的字數更多（文字是字、漫畫是張、有聲書是毫秒）。位置一樣或
  /// 在前面都不算。只比位置，不比新舊；呼叫端先用 [decideSync] 判新舊。
  ///
  /// 存著的目錄永遠是閱讀順序（反轉目錄由 `BookTocReverser` 翻好，ADR
  /// 0085），[SyncedProgress.chapterIndexIn] 會把另一台的序號方向對回這台
  /// 存著的序號，所以序號大的就是讀者實際閱讀時後面的章。
  static bool isAhead({
    required Book book,
    required SyncRecord remote,
    required List<String> titles,
    List<String>? ids,
  }) {
    if (remote.deleted) return false;
    final position = SyncedProgress.fromRecord(remote);
    // 兩台目錄方向相反、雲端的序號超出這台的目錄、章名也對不到：換算不出
    // 是哪一章，不算在後面（寧可不接，也不把前面的章當成後面）。
    final reversedThere = position.tocReversed;
    if (reversedThere != null &&
        reversedThere != book.getReverseToc() &&
        position.chapterId.isEmpty &&
        position.chapterIndex >= titles.length &&
        !titles.any((title) => title.trim() == position.chapterTitle.trim())) {
      return false;
    }
    final index = position.chapterIndexIn(
      titles,
      ids: ids,
      reversed: book.getReverseToc(),
    );
    return index > book.chapterIndex ||
        (index == book.chapterIndex && position.charOffset > book.charOffset);
  }

  /// [isAhead] 的這台版本：讀這本書的目錄與本地漫畫的章指紋再比。
  Future<bool> isAheadOn(Book book, SyncRecord remote) async => isAhead(
    book: book,
    remote: remote,
    titles: await chapterDao.titlesByBook(book.bookUrl),
    ids: await chapterIdsOf(book, chapterDao),
  );

  /// 書架上每個身分（[keyOf]）最近讀的那一本。同一本書從兩個書源都加進書架
  /// 時，同步只跟著最近讀的那本。還沒有指紋的本地書（這一版以前匯入的）先
  /// 在背景 isolate 補算，進度才照指紋對上。
  Future<Map<String, Book>> shelfBooks() async {
    var shelf = await bookDao.getInBookshelf();
    if (shelf.any((book) => book.isLocal && book.fileFingerprint == null) &&
        await fillLocalBookFingerprints(bookDao, run: _run) > 0) {
      // 補到的書換成有指紋的那份。
      shelf = await bookDao.getInBookshelf();
    }
    final books = <String, Book>{};
    for (final book in shelf) {
      final key = keyOf(book);
      final existing = books[key];
      if (existing == null || book.durChapterTime > existing.durChapterTime) {
        books[key] = book;
      }
    }
    return books;
  }

  /// 把 [remote] 套用到 [book]，傳回套用後這台的紀錄（章節序號照這台的
  /// 目錄對過）。
  Future<SyncRecord> applyTo(Book book, SyncRecord remote) async =>
      (await _applyTo(book, remote))!;

  /// [applyTo]；背景同步給 [unless]，寫進資料庫之前才問（中間沒有 await），
  /// 成立就不寫、傳回 null：讀目錄的途中書被打開了，不在閱讀器底下改位置。這段
  /// 時間讀過又關掉的也不寫：位置和比對時的 [book] 不同，下一輪再比。
  Future<SyncRecord?> _applyTo(
    Book book,
    SyncRecord remote, {
    bool Function()? unless,
  }) async {
    final position = SyncedProgress.fromRecord(remote);
    final titles = await chapterDao.titlesByBook(book.bookUrl);
    final ids = await chapterIdsOf(book, chapterDao);
    final reversed = book.getReverseToc();
    final index = position.chapterIndexIn(titles, ids: ids, reversed: reversed);
    final title = titles.isEmpty ? position.chapterTitle : titles[index];
    final repeats =
        title.trim().isNotEmpty &&
        titles.where((each) => each == title).length > 1;
    final written = await bookDao.transaction(() async {
      if (unless != null) {
        final current = await bookDao.getByUrl(book.bookUrl);
        final same =
            current != null &&
            current.chapterIndex == book.chapterIndex &&
            current.charOffset == book.charOffset &&
            current.progressTime == book.progressTime;
        if (!same || unless()) return false;
      }
      await bookDao.applySyncedProgress(
        book.bookUrl,
        chapterIndex: index,
        chapterTitle: title,
        charOffset: position.charOffset,
        time: remote.time,
      );
      return true;
    });
    if (!written) return null;
    return SyncRecord(
      time: remote.time,
      data: {
        'chapterIndex': index,
        'charOffset': position.charOffset,
        'chapterTitle': title,
        if (ids != null && ids.isNotEmpty) 'chapterId': ids[index],
        'tocReversed': reversed,
        if (repeats) 'titleRepeats': true,
      },
    );
  }
}

/// 書架上每本書「讀到的章名在目錄裡重不重複」，問過就記著：問一次要把那
/// 本書的目錄整份讀過，上千本書每次同步都問，要讀上百 MB。目錄換過或補正過
/// 章名的書（[ChapterDao.changedTitleBooks]）、換了章的書才重問。
class RepeatedTitles {
  /// 網址 → 問的章名與答案。
  Map<String, ({String title, bool repeats})> _known = {};

  /// 目錄變過幾次；問的途中又變了，答案就不記。
  int _changes = 0;

  /// 資料庫有變動（`AppDatabase.tableUpdates`）。
  void databaseChanged(Set<TableUpdate> updates, {required String chapters}) {
    final books = ChapterDao.changedTitleBooks(updates).toSet();
    if (books.isEmpty) {
      // 整批清掉不在書架上的目錄時沒有逐本通知，不知道是哪幾本。
      final removed = updates.any(
        (update) =>
            update.table == chapters && update.kind == UpdateKind.delete,
      );
      if (!removed) return;
      _known = {};
    }
    _changes++;
    books.forEach(_known.remove);
  }

  /// [titles]（書的網址 → 讀到的章名）裡章名重複的書，同
  /// [ChapterDao.booksWithRepeatedTitle]。
  Future<Set<String>> among(
    Map<String, String> titles,
    ChapterDao chapterDao,
  ) async {
    final changes = _changes;
    final known = {
      for (final MapEntry(key: url, value: title) in titles.entries)
        if (_known[url] case final answer? when answer.title == title)
          url: answer,
    };
    final asked = {
      for (final MapEntry(key: url, value: title) in titles.entries)
        if (!known.containsKey(url)) url: title,
    };
    if (asked.isNotEmpty) {
      final repeated = await chapterDao.booksWithRepeatedTitle(asked);
      for (final MapEntry(key: url, value: title) in asked.entries) {
        known[url] = (title: title, repeats: repeated.contains(url));
      }
    }
    if (changes == _changes) _known = known;
    return {
      for (final MapEntry(key: url, value: answer) in known.entries)
        if (answer.repeats) url,
    };
  }
}

/// 另一台同步來的一本書的進度。
class SyncedProgress {
  const SyncedProgress({
    required this.chapterIndex,
    required this.charOffset,
    required this.chapterTitle,
    required this.time,
    this.chapterId = '',
    this.tocReversed,
  });

  factory SyncedProgress.fromRecord(SyncRecord record) {
    int asInt(Object? value) => value is int && value >= 0 ? value : 0;
    final title = record.data['chapterTitle'];
    final id = record.data['chapterId'];
    final reversed = record.data['tocReversed'];
    return SyncedProgress(
      chapterIndex: asInt(record.data['chapterIndex']),
      charOffset: asInt(record.data['charOffset']),
      chapterTitle: title is String ? title : '',
      chapterId: id is String ? id : '',
      time: record.time,
      tocReversed: reversed is bool ? reversed : null,
    );
  }

  /// 本地漫畫那一話的章指紋；其他書是空的。
  final String chapterId;

  final int chapterIndex;
  final int charOffset;
  final String chapterTitle;
  final int time;

  /// [chapterIndex] 照的目錄方向（反轉目錄，ADR 0085）；null 是舊版送的，
  /// 當成和這台的書一樣。
  final bool? tocReversed;

  /// 這台目錄（[titles]，[reversed] 是這台的書反轉了沒）裡對應的章節
  /// 序號。兩台的書源或目錄版本不同時，同一個序號可能是不同章：先找同名
  /// 的章（離原序號最近的那個），找不到才照序號，超出目錄就停在最後一章。
  /// 另一台的目錄方向和這台不同時，序號先從目錄的另一頭數。
  ///
  /// 本地漫畫給了這台每一話的章指紋（[ids]）時先照章指紋找。
  int chapterIndexIn(
    List<String> titles, {
    List<String>? ids,
    required bool reversed,
  }) {
    if (chapterId.isNotEmpty && ids != null) {
      final byId = ids.indexOf(chapterId);
      if (byId >= 0) return byId;
    }
    if (titles.isEmpty) return chapterIndex;
    final index =
        tocReversed != null &&
            tocReversed != reversed &&
            chapterIndex < titles.length
        ? titles.length - 1 - chapterIndex
        : chapterIndex;
    final wanted = chapterTitle.trim();
    if (wanted.isNotEmpty) {
      if (index < titles.length && titles[index].trim() == wanted) {
        return index;
      }
      int? best;
      for (var i = 0; i < titles.length; i++) {
        if (titles[i].trim() != wanted) continue;
        if (best == null || (i - index).abs() < (best - index).abs()) {
          best = i;
        }
      }
      if (best != null) return best;
    }
    return index.clamp(0, titles.length - 1);
  }
}
