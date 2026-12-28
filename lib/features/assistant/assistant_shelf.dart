import 'package:flutter/foundation.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';

const _kinds = {
  '小說': BookSourceKind.novel,
  '漫畫': BookSourceKind.comic,
  '有聲書': BookSourceKind.audio,
};

enum _Operation {
  open('開書'),
  add('加入分組'),
  ungroup('移出分組'),
  remove('移出書架'),
  update('檢查更新'),
  download('整本下載'),
  clear('清除下載');

  const _Operation(this.label);
  final String label;
}

typedef _Selection = ({List<Book> books, Set<BookRevision> revisions});

/// 書架內容只在手機上比對，外來書名、作者、網址、正文不傳給模型。
final class AssistantShelf {
  AssistantShelf(this.shelf, {this._downloads, this._storage, this.settings});
  final SettingsProvider? settings;

  final BookshelfProvider shelf;
  final DownloadService? _downloads;
  final BookStorageService? _storage;
  BookDao get _dao => shelf.bookDao;

  static const _filters = {
    'title': '書名全名，多本以換行分隔',
    'author': '作者全名',
    'kind': '小說、漫畫或有聲書',
    'group': '現有分組全名',
    'origin': '本地或網路',
    'all': '只有明確指定全書架時填「全部」，不可帶篩選',
  };

  List<AssistantAction> get actions => [
    for (final op in _Operation.values)
      AssistantAction(
        'shelf_${op.name}',
        '${op.label}。必填至少一項篩選或全部。加入分組時可新建分組。',
        {
          ..._filters,
          if (op == _Operation.add || op == _Operation.ungroup)
            'target': '要加入或移出的分組全名',
        },
        (args) => _prepare(op, args),
        optional: _filters.keys.toSet(),
      ),
    for (final action in ReaderStartAction.values)
      AssistantAction(
        'reader_${action.name}',
        action == ReaderStartAction.bookmark
            ? '打開小說，在上次讀到的位置加入書籤'
            : '打開小說的進階選單。重刷無法復原，請讀者自行進入「讀過的地圖」按「重刷」並確認，助手不能代按。',
        _novel,
        (args) => _reader(args, action),
        optional: const {'author'},
      ),
    AssistantAction(
      'mine_scan',
      '查看一本小說的掃雷結果，只在手機列出章號',
      _novel,
      (args) => _reader(args, null),
      optional: const {'author'},
    ),
    AssistantAction('create_group', '建立空分組', {'name': '分組全名'}, _createGroup),
    AssistantAction('delete_group', '刪除分組，保留書', {'name': '分組全名'}, _deleteGroup),
    AssistantAction('rename_group', '重新命名分組', {
      'name': '分組全名',
      'newName': '新名稱',
    }, _renameGroup),
  ];

  static const _novel = {'title': '書架上一本小說的完整書名', 'author': '作者全名'};
  Future<AssistantPlan> _reader(
    AssistantArgs args,
    ReaderStartAction? action,
  ) async {
    final query = {...args, 'kind': '小說'};
    final selection = await _select(query);
    if (selection.books.length != 1) return _stop('請指定書架上的一本小說');
    final book = selection.books.single;
    if (action != null) {
      return AssistantPlan(() async {
        if (!await _same(selection, query)) {
          return const AssistantResult.stopped('書架已變動，沒有執行');
        }
        return AssistantResult(
          '開啟《${book.name}》',
          book: book,
          readerAction: action,
        );
      });
    }
    final words = settings?.mineWords ?? const <String>[];
    if (words.isEmpty) return _stop('雷點清單是空的');
    final scan = MineScan(getIt<AppDatabase>());
    return AssistantPlan(() async {
      final result = await scan.run(book, words);
      if (result == null ||
          !listEquals(words, settings?.mineWords) ||
          !await _same(selection, query)) {
        return const AssistantResult.stopped('掃雷已中斷，請重新掃描');
      }
      if (result.scanned == 0) return const AssistantResult.stopped('尚無正文可掃描');
      final found = result.chapters.isEmpty
          ? '未發現雷點'
          : '可能踩雷：第 ${result.chapters} 章';
      return AssistantResult(
        result.scanned == result.total
            ? found
            : '$found（已掃描 ${result.scanned} / ${result.total} 章）',
      );
    }, cancelRead: scan.cancel);
  }

  static AssistantPlan _stop(String reason) =>
      AssistantPlan.answer(AssistantResult.stopped(reason));

  Future<BookGroup?> _group(String name) async {
    final found = (await shelf.readGroups()).where((g) => g.name == name);
    if (found.length > 1) throw const FormatException('有同名分組，請先在書架改名');
    return found.firstOrNull;
  }

  Future<bool> _unchanged(BookGroup group) async {
    final now = await _group(group.name);
    return now?.id == group.id && now?.syncId == group.syncId;
  }

  Future<AssistantResult> _createGroupNow(String name) => _dao.transaction(
    () async {
      if (await _group(name) != null) {
        return const AssistantResult.stopped('已有這個分組');
      }
      final group = await shelf.createGroup(name);
      if (group == null) return const AssistantResult.stopped('沒有可用的分組');
      return AssistantResult(
        '已建立分組「$name」',
        undo: () => _dao.transaction(() async {
          if (!await _unchanged(group) ||
              (await _dao.getInBookshelf()).any((b) => b.hasGroup(group.id))) {
            throw StateError('分組已變動');
          }
          await shelf.deleteGroup(group);
        }),
      );
    },
  );

  AssistantPlan _createGroup(AssistantArgs args) =>
      AssistantPlan(() => _createGroupNow(args['name']!));

  Future<AssistantPlan> _deleteGroup(AssistantArgs args) async {
    final group = await _group(args['name']!);
    if (group == null) return _stop('找不到這個分組');
    final selection = await _select({'group': group.name});
    return AssistantPlan(
      () => _dao.transaction(() async {
        if (!await _unchanged(group) ||
            !await _same(selection, {'group': group.name})) {
          return const AssistantResult.stopped('分組已變動，沒有刪除');
        }
        await shelf.deleteGroup(group);
        return AssistantResult('已刪除分組「${group.name}」');
      }),
      impact: AssistantImpact(
        action: '刪除分組',
        message: '「${group.name}」的 ${selection.books.length} 本書會留在書架。',
        irreversible: true,
      ),
    );
  }

  Future<AssistantPlan> _renameGroup(AssistantArgs args) async {
    final group = await _group(args['name']!);
    final name = args['newName']!;
    if (group == null) return _stop('找不到這個分組');
    final old = group.name;
    final count = (await _select({'group': old})).books.length;
    return AssistantPlan(
      () => _dao.transaction(() async {
        if (!await _unchanged(group) || await _group(name) != null) {
          return const AssistantResult.stopped('分組已變動或名稱重複');
        }
        await shelf.renameGroup(group, name);
        return AssistantResult(
          '「$old」已改為「$name」',
          undo: () => _dao.transaction(() async {
            final now = await _group(name);
            if (now == null ||
                now.id != group.id ||
                now.syncId != group.syncId ||
                await _group(old) != null) {
              throw StateError('分組已變動');
            }
            await shelf.renameGroup(now, old);
          }),
        );
      }),
      impact: AssistantImpact(
        action: '重新命名',
        message: '分組「$old」有 $count 本書，會改名為「$name」。',
      ),
    );
  }

  Future<_Selection> _select(AssistantArgs args) async {
    final all = args['all'];
    final filters = args.keys.where(_filters.containsKey);
    if (filters.isEmpty ||
        (all != null && (all != '全部' || filters.length != 1))) {
      throw const FormatException('請指定書或範圍');
    }
    final kind = args['kind'];
    final origin = args['origin'];
    if (kind != null && !_kinds.containsKey(kind) ||
        ![null, '本地', '網路'].contains(origin)) {
      throw const FormatException('書的類別或來源不符');
    }
    final group = args['group'] == null ? null : await _group(args['group']!);
    if (args.containsKey('group') && group == null) {
      return (books: <Book>[], revisions: <BookRevision>{});
    }
    final titles = args['title']?.split('\n').map(normalizeSearchText).toSet();
    final author = args['author'] == null
        ? null
        : normalizeSearchText(args['author']);
    final books = <Book>[];
    final revisions = await _dao.shelfRevisions((b) {
      if (group != null && !b.hasGroup(group.id) ||
          kind != null && b.bookKind != _kinds[kind] ||
          origin != null && b.isLocal != (origin == '本地') ||
          author != null && normalizeSearchText(b.author) != author ||
          titles != null && !titles.contains(normalizeSearchText(b.name))) {
        return false;
      }
      books.add(b);
      return true;
    });
    if (titles != null && books.isNotEmpty) {
      final found = books.map((b) => normalizeSearchText(b.name)).toSet();
      if (found.length != books.length) {
        throw const FormatException('有同名的書，請指定作者或類別');
      }
      if (found.length != titles.length) {
        throw const FormatException('部分書不在書架，沒有執行');
      }
    }
    return (books: books, revisions: revisions.toSet());
  }

  Future<bool> _same(_Selection before, AssistantArgs args) async =>
      setEquals(before.revisions, (await _select(args)).revisions);

  Future<AssistantPlan> _prepare(_Operation op, AssistantArgs args) async {
    final selection = await _select(args);
    final online = [
      _Operation.update,
      _Operation.download,
      _Operation.clear,
    ].contains(op);
    var books = selection.books.where((b) => !online || !b.isLocal).toList();
    if (books.isEmpty) {
      return _stop(selection.books.isEmpty ? '書架上找不到符合的書' : '本地書不需要下載或檢查更新');
    }
    if (op == _Operation.open && books.length != 1) return _stop('請指定一本書');
    final target = args['target'];
    final group = target == null ? null : await _group(target);
    if (op == _Operation.ungroup && group == null) return _stop('找不到這個分組');
    if (group != null) {
      // 確認時只列真的會變的書。
      final joining = op == _Operation.add;
      books = [
        for (final b in books)
          if (b.hasGroup(group.id) != joining) b,
      ];
      if (books.isEmpty) return _stop('分組沒有變動');
    }
    final destructive = [_Operation.clear, _Operation.remove].contains(op);
    final mustAsk =
        destructive ||
        op == _Operation.ungroup ||
        (op != _Operation.open &&
            (selection.books.length > 1 || args['all'] != null));
    final action = op.label;
    final names = [
      for (final b in books)
        '《${b.name}》${b.author}（${_kinds.keys.firstWhere((k) => _kinds[k] == b.bookKind, orElse: () => '其他')}）',
    ];
    final consequence = switch (op) {
      _Operation.remove => '會刪除封面、下載與夜讀內的本地書副本，保留匯入原檔。未同步的進度可能遺失。',
      _Operation.clear => '刪除已下載的內容。書架會再下載小說和漫畫，音訊需手動下載。',
      _Operation.add =>
        group == null ? '會建立分組「$target」。' : '加入「$target」，保留原分組。',
      _Operation.ungroup => '只移出「$target」，保留書。',
      _Operation.download => '已暫停或失敗的下載仍需手動繼續或重試。',
      _ => '',
    };
    final urls = books.map((b) => b.bookUrl).toSet();
    // 上千本逐一連網要很久，做到一半可以停。
    var stopped = false;
    String done(String action, int count) =>
        '$action $count／${books.length} 本${stopped ? '，已停止' : ''}';
    return AssistantPlan(
      () async {
        if (!await _same(selection, args)) {
          return const AssistantResult.stopped('書架已變動，沒有執行');
        }
        switch (op) {
          case _Operation.open:
            return AssistantResult(
              '開啟《${books.single.name}》',
              book: books.single,
            );
          case _Operation.add:
          case _Operation.ungroup:
            return _membership(
              books,
              selection,
              group,
              target!,
              op == _Operation.add,
            );
          case _Operation.remove:
            await shelf.deleteBooks(urls);
            return AssistantResult('已從書架移出 ${books.length} 本書');
          case _Operation.update:
            final result = await shelf.batchCheckUpdate(
              urls,
              ending: () => stopped,
            );
            final checked = result.results
                .where((r) => !r.failed && !r.skipped)
                .length;
            return AssistantResult(done('檢查更新完成', checked));
          case _Operation.download:
          case _Operation.clear:
            var completed = 0;
            for (final book in books) {
              if (stopped) break;
              try {
                if (!selection.revisions.contains(
                  await _dao.revisionOf(book.bookUrl),
                )) {
                  continue;
                }
                if (op == _Operation.clear) {
                  await (_storage ?? BookStorageService()).clearDownloads(book);
                } else if (!await _queue(book)) {
                  continue;
                }
                completed++;
              } catch (_) {
                // 單本無法讀取時照樣處理其餘已確認的書。
              }
            }
            return AssistantResult(
              done(op == _Operation.clear ? '已清除下載' : '已排入下載', completed),
            );
        }
      },
      stop: online ? () => stopped = true : null,
      impact: !mustAsk
          ? null
          : AssistantImpact(
              action: action,
              message: [
                '${books.length} 本書',
                if (consequence.isNotEmpty) consequence,
              ].join('\n'),
              irreversible: destructive,
              items: names,
            ),
    );
  }

  Future<bool> _queue(Book book) async {
    final source = await getIt<BookSourceDao>().getByUrl(book.origin);
    if (source == null || !source.isReadingEnabledByRuntime) return false;
    final chapters = await shelf.chapterDao.getByBook(book.bookUrl);
    if (chapters.isEmpty) return false;
    return await (_downloads ?? DownloadService()).addDownloadTask(
          book,
          chapters,
        ) !=
        DownloadRequestOutcome.dropped;
  }

  Future<AssistantResult> _membership(
    List<Book> books,
    _Selection selection,
    BookGroup? existing,
    String name,
    bool add,
  ) => _dao.transaction(() async {
    if (existing != null
        ? !await _unchanged(existing)
        : await _group(name) != null) {
      return const AssistantResult.stopped('分組已變動，沒有執行');
    }
    final group = existing ?? await shelf.createGroup(name);
    if (group == null) return const AssistantResult.stopped('沒有可用的分組');
    final changed = books
        .where((b) => b.hasGroup(group.id) != add)
        .map((b) => b.bookUrl)
        .toSet();
    if (changed.isEmpty) return const AssistantResult.stopped('分組沒有變動');
    Future<void> update(bool join) async {
      final current = <Book>[];
      final revisions = await _dao.shelfRevisions((b) {
        if (!changed.contains(b.bookUrl)) return false;
        current.add(b);
        return true;
      });
      if (revisions.length != changed.length ||
          !selection.revisions.containsAll(revisions) ||
          current.any((b) => b.hasGroup(group.id) == join) ||
          !await _unchanged(group)) {
        throw StateError('書架已變動');
      }
      if (join) {
        await shelf.addBooksToGroups(changed, {group.id});
      } else {
        final batches = <int, Set<String>>{};
        for (final book in current) {
          (batches[book.group] ??= {}).add(book.bookUrl);
        }
        final groups = await shelf.readGroups();
        for (final batch in batches.entries) {
          await shelf.setBookGroups(batch.value, {
            for (final g in groups)
              if (g.id != group.id && batch.key & g.id != 0) g.id,
          });
        }
      }
    }

    await update(add);
    return AssistantResult(
      '已將 ${changed.length} 本書${add ? '加入' : '移出'}「$name」',
      undo: () => _dao.transaction(() async {
        await update(!add);
        if (existing == null &&
            !(await _dao.getInBookshelf()).any((b) => b.hasGroup(group.id))) {
          await shelf.deleteGroup(group);
        }
      }),
    );
  });
}
