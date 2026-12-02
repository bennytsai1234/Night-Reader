import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';

import 'progress_sync.dart';
import 'sync_kind.dart';
import 'sync_records.dart';

/// 書架分組的同步（ADR 0039、0092）：分組的名稱與順序一筆（`g:<syncId>`），
/// 每本書在哪幾組一筆（`b:<書名加作者>`，本地書不在這裡）。全面同步時才跑，
/// 舊版不讀不寫這份檔。
///
/// 分組的 `syncId` 在兩台之間認同一組（資料庫的位元編號各台自己配）；
/// 書的歸屬存 `syncId` 清單，套用時換成這台的位元。同一個書鍵在這台有好幾
/// 本網路書（不同書源）時取聯集，套用時寫進這個書鍵底下每一本。
class ShelfGroupSync extends SyncKind {
  ShelfGroupSync({
    BookGroupDao? groups,
    BookDao? books,
    bool Function(String key)? isOpen,
  }) : _groups = groups ?? getIt<BookGroupDao>(),
       _books = books ?? getIt<BookDao>(),
       _isOpen = isOpen ?? _never;

  final BookGroupDao _groups;
  final BookDao _books;
  final bool Function(String key) _isOpen;

  static bool _never(String key) => false;

  static const String kind = 'shelf_groups';

  static const String _groupPrefix = 'g:';
  static const String _bookPrefix = 'b:';

  /// 分組最多 64 個位元（同 Legado）；最高位那一組的編號是負數。
  static const int _groupBits = 64;

  @override
  String get name => kind;

  static SyncRecord groupRecordOf(BookGroup group) => SyncRecord(
    time: 0,
    data: {'name': group.groupName, 'order': group.order},
  );

  static SyncRecord bookRecordOf(Iterable<String> syncIds) => SyncRecord(
    time: 0,
    data: {
      'groups': [...syncIds]..sort(),
    },
  );

  /// 讀者自己建的分組（Legado 的固定分組不同步），識別碼是空的略過。
  Future<List<BookGroup>> _userGroups() async => [
    for (final group in await _groups.getAll())
      if (BookGroup.isUserGroupId(group.groupId)) group,
  ];

  /// 書架上的網路書照書名加作者分（同書架同步，`ProgressSync.keyOf`）；
  /// 本地書的分組不同步。
  Future<Map<String, List<Book>>> _shelf() async {
    final shelf = <String, List<Book>>{};
    for (final book in await _books.getInBookshelf()) {
      if (book.isLocal) continue;
      (shelf[ProgressSync.keyOf(book)] ??= []).add(book);
    }
    return shelf;
  }

  /// 位元遮罩裡有哪幾組（照識別碼排）；沒有識別碼的分組不算。
  static List<String> _syncIdsOf(int mask, List<BookGroup> groups) => [
    for (final group in groups)
      if (group.syncId case final syncId?
          when syncId.isNotEmpty && (mask & group.groupId) != 0)
        syncId,
  ]..sort();

  static String _syncIdOf(String key) => key.substring(_groupPrefix.length);

  static String _bookKeyOf(String key) => key.substring(_bookPrefix.length);

  static String _nameOf(SyncRecord record) {
    final name = record.data['name'];
    return name is String ? name.trim() : '';
  }

  static int _orderOf(SyncRecord record) {
    final order = record.data['order'];
    return order is int ? order : 0;
  }

  static Iterable<String> _groupIdsOf(SyncRecord record) {
    final groups = record.data['groups'];
    return groups is List ? groups.whereType<String>() : const [];
  }

  @override
  Future<Map<String, SyncRecord>> local() async {
    final groups = await _userGroups();
    final records = <String, SyncRecord>{
      for (final group in groups)
        if (group.syncId case final syncId? when syncId.isNotEmpty)
          '$_groupPrefix$syncId': groupRecordOf(group),
    };
    final shelf = await _shelf();
    for (final MapEntry(key: key, value: books) in shelf.entries) {
      var mask = 0;
      for (final book in books) {
        mask |= book.group;
      }
      // 第 64 組是負數，不能拿大於 0 判斷有沒有分組。
      if (mask == 0) continue;
      final syncIds = _syncIdsOf(mask, groups);
      if (syncIds.isEmpty) continue;
      records['$_bookPrefix$key'] = bookRecordOf(syncIds);
    }
    return records;
  }

  /// 這次沒有上次同步紀錄的書鍵（`b:`）：套用時把本機原本的分組和雲端的
  /// 聯集起來，下一次全面同步再把聯集送上去（兩輪收斂）。
  Set<String> _firstSyncBooks = const {};

  /// 雲端標成刪除的分組：書的歸屬還指著它時當作已經不在這組，不必等。
  Set<String> _deletedCloudGroups = const {};

  /// 第一次同步的分組照名稱一對一配對：本機還沒有上次同步紀錄的分組，改用
  /// 雲端還沒被配走、未刪除、也不在上次紀錄裡的同名分組的識別碼，免得兩台
  /// 各自建的同名分組各留一份。書的歸屬清單裡的舊識別碼一起換掉，排序後
  /// 回傳；有改就讓書架重讀。
  @override
  Future<Map<String, SyncRecord>> reconcile(
    Map<String, SyncRecord> local,
    Map<String, SyncRecord> remote,
    Map<String, SyncBaseEntry> base,
  ) async {
    _firstSyncBooks = {
      for (final key in {...local.keys, ...remote.keys})
        if (key.startsWith(_bookPrefix) && !base.containsKey(key)) key,
    };
    _deletedCloudGroups = {
      for (final MapEntry(:key, :value) in remote.entries)
        if (key.startsWith(_groupPrefix) && value.deleted) _syncIdOf(key),
    };

    final pending = {
      for (final MapEntry(:key, :value) in local.entries)
        if (key.startsWith(_groupPrefix) && !base.containsKey(key))
          _syncIdOf(key): value,
    };
    if (pending.isEmpty) return local;

    bool freeCloudGroup(MapEntry<String, SyncRecord> entry) =>
        entry.key.startsWith(_groupPrefix) &&
        !entry.value.deleted &&
        !base.containsKey(entry.key);

    // 識別碼相同的就是同一組（還原備份、上次沒記成同步過的），先配給它自己，
    // 不讓另一個同名的分組把它搶走。
    final claimed = <String>{
      for (final id in pending.keys)
        if (remote['$_groupPrefix$id'] case final theirs?
            when !theirs.deleted && !base.containsKey('$_groupPrefix$id'))
          id,
    };

    int byOrderThenKey(
      ({String id, SyncRecord record}) a,
      ({String id, SyncRecord record}) b,
    ) {
      final order = _orderOf(a.record).compareTo(_orderOf(b.record));
      return order != 0 ? order : a.id.compareTo(b.id);
    }

    final waiting = [
      for (final MapEntry(key: id, value: record) in pending.entries)
        if (!claimed.contains(id)) (id: id, record: record),
    ]..sort(byOrderThenKey);
    final free = [
      for (final entry in remote.entries)
        if (freeCloudGroup(entry) && !claimed.contains(_syncIdOf(entry.key)))
          (id: _syncIdOf(entry.key), record: entry.value),
    ]..sort(byOrderThenKey);

    final targets = <String, String>{};
    for (final mine in waiting) {
      final index = free.indexWhere(
        (theirs) => _nameOf(theirs.record) == _nameOf(mine.record),
      );
      if (index < 0) continue;
      final theirs = free.removeAt(index);
      targets[mine.id] = theirs.id;
      claimed.add(theirs.id);
    }
    if (targets.isEmpty) return local;

    final groups = await _userGroups();
    for (final MapEntry(key: oldId, value: newId) in targets.entries) {
      for (final group in groups) {
        if (group.syncId != oldId) continue;
        await _groups.setSyncId(group.groupId, newId);
        break;
      }
    }

    String replaceId(String id) => targets[id] ?? id;
    final aligned = <String, SyncRecord>{};
    for (final MapEntry(:key, :value) in local.entries) {
      if (key.startsWith(_groupPrefix)) {
        aligned['$_groupPrefix${replaceId(_syncIdOf(key))}'] = value;
      } else if (key.startsWith(_bookPrefix)) {
        aligned[key] = bookRecordOf(_groupIdsOf(value).map(replaceId).toSet());
      } else {
        aligned[key] = value;
      }
    }
    AppEventBus().fire(AppEventBus.upBookshelf);
    return aligned;
  }

  /// 開著的書不在背景改，下次同步再比。
  @override
  bool canApply(String key, SyncRecord? local) =>
      !key.startsWith(_bookPrefix) || !_isOpen(_bookKeyOf(key));

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final applied = <String, SyncRecord>{};
    var changed = false;
    await _groups.attachedDatabase.transaction(() async {
      final groups = await _userGroups();
      var used = 0;
      for (final group in groups) {
        used |= group.groupId;
      }

      // 先刪：本機那組刪掉，書上的位元由 deleteGroup 一起拿掉，空出來的位元
      // 接著可以配給雲端的新分組。
      for (final MapEntry(:key, :value) in remote.entries) {
        if (!key.startsWith(_groupPrefix) || !value.deleted) continue;
        final syncId = _syncIdOf(key);
        final index = groups.indexWhere((group) => group.syncId == syncId);
        if (index >= 0) {
          final group = groups.removeAt(index);
          await _groups.deleteGroup(group.groupId);
          used &= ~group.groupId;
          changed = true;
        }
        applied[key] = value;
      }

      // 再改名與順序：照雲端的順序原樣寫，不重編其他分組；本機沒有的分組
      // 留到最後建。
      final creates = <MapEntry<String, SyncRecord>>[];
      for (final MapEntry(:key, :value) in remote.entries) {
        if (!key.startsWith(_groupPrefix) || value.deleted) continue;
        final name = _nameOf(value);
        if (name.isEmpty) continue;
        final order = _orderOf(value);
        final syncId = _syncIdOf(key);
        BookGroup? group;
        for (final item in groups) {
          if (item.syncId != syncId) continue;
          group = item;
          break;
        }
        if (group == null) {
          creates.add(MapEntry(key, value));
          continue;
        }
        if (group.groupName != name) {
          await _groups.rename(group.groupId, name);
          group.groupName = name;
          changed = true;
        }
        if (group.order != order) {
          await _groups.setOrder(group.groupId, order);
          group.order = order;
          changed = true;
        }
        applied[key] = groupRecordOf(group);
      }

      // 最後建新組：位元自己配，不連呼 nextGroupId（每次都從目前的分組重算，
      // 同一批會配到同一個位元）。64 個都用完時這組不套用、留在雲端。
      creates.sort((a, b) {
        final order = _orderOf(a.value).compareTo(_orderOf(b.value));
        return order != 0 ? order : a.key.compareTo(b.key);
      });
      final bySyncId = <String, BookGroup>{
        for (final group in groups) ?group.syncId: group,
      };
      for (final entry in creates) {
        final bit = _freeBit(used);
        if (bit == null) break;
        final group = BookGroup(
          groupId: bit,
          groupName: _nameOf(entry.value),
          order: _orderOf(entry.value),
          syncId: _syncIdOf(entry.key),
        );
        await _groups.upsert(group);
        used |= bit;
        groups.add(group);
        bySyncId[group.syncId!] = group;
        applied[entry.key] = groupRecordOf(group);
        changed = true;
      }

      // 再套書的歸屬：識別碼換成本機的位元，只寫 group 欄（不整本寫回，免得
      // 蓋掉閱讀進度）。
      final shelf = await _shelf();
      for (final MapEntry(:key, :value) in remote.entries) {
        if (!key.startsWith(_bookPrefix)) continue;
        final bookKey = _bookKeyOf(key);
        if (_isOpen(bookKey)) continue;
        final books = shelf[bookKey];
        // 這台書架上沒有這個書鍵的網路書（書架同步跳過、只剩同名本地書）：
        // 不套用、不記成同步過，之後書架上有這本書時再套用。
        if (books == null || books.isEmpty) {
          if (value.deleted) applied[key] = value;
          continue;
        }
        if (value.deleted) {
          await _books.setBookGroups([
            for (final book in books) book.bookUrl,
          ], 0);
          for (final book in books) {
            book.group = 0;
          }
          applied[key] = value;
          changed = true;
          continue;
        }
        var mask = 0;
        var waiting = false;
        for (final id in _groupIdsOf(value)) {
          if (bySyncId[id] case final group?) {
            mask |= group.groupId;
          } else if (!_deletedCloudGroups.contains(id)) {
            waiting = true;
          }
        }
        // 有一組這台還建不起來（64 組滿了，或雲端那組的紀錄壞了）：這本先
        // 不套用、不記成同步過，等那組建起來再套；少套一組會被當成這台把
        // 書移出那組，再同步回去。
        if (waiting) continue;
        if (_firstSyncBooks.contains(key)) {
          // 第一次同步：本機原本的分組留著，加上雲端的；回傳雲端那筆，下一次
          // 全面同步本機和上次紀錄不同，就把聯集送上去。
          for (final book in books) {
            mask |= book.group;
          }
          applied[key] = value;
        } else {
          applied[key] = bookRecordOf(_syncIdsOf(mask, groups));
        }
        await _books.setBookGroups([
          for (final book in books) book.bookUrl,
        ], mask);
        for (final book in books) {
          book.group = mask;
        }
        changed = true;
      }
    });

    if (changed) AppEventBus().fire(AppEventBus.upBookshelf);
    return applied;
  }

  /// 下一個沒人用的位元；64 個都用完回 null。
  static int? _freeBit(int used) {
    for (var bit = 0; bit < _groupBits; bit++) {
      final id = 1 << bit;
      if ((used & id) == 0) return id;
    }
    return null;
  }
}
