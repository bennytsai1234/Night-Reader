import 'package:flutter/foundation.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// 搜尋、發現與 AI 找書都在收到原始書單後、合併不同書源之前套用。
/// 自動判斷留在書單上，只有讀者親手做的選擇才跟著設定走。
class HiddenBooks extends ChangeNotifier {
  HiddenBooks(this._prefs) {
    _read();
  }

  static HiddenBooks get current {
    if (!getIt.isRegistered<HiddenBooks>()) {
      final books = HiddenBooks(
        getIt.isRegistered<SharedPreferences>()
            ? getIt<SharedPreferences>()
            : null,
      );
      SettingsSync.applied.addListener(books._reload);
      getIt.registerSingleton<HiddenBooks>(books, dispose: (b) => b.dispose());
    }
    return getIt<HiddenBooks>();
  }

  final SharedPreferences? _prefs;
  final _writes = Lock();
  Set<String> _choices = {};

  void _read() {
    final values = _prefs?.get(PreferKey.hiddenBooks);
    _choices = values is List ? values.whereType<String>().toSet() : {};
  }

  void _reload() {
    final previous = _choices;
    _read();
    if (!setEquals(previous, _choices)) notifyListeners();
  }

  @override
  void dispose() {
    SettingsSync.applied.removeListener(_reload);
    super.dispose();
  }

  bool hides(SearchBook book, {String? query}) {
    if (_choices.isNotEmpty) {
      final keys = BookListEntry.keysOf(book);
      if (_choices.contains(keys.show)) return false;
      if (_choices.contains(keys.hide) || _choices.contains(keys.site)) {
        return true;
      }
    }
    return book is BookListEntry &&
        book.suspicious &&
        (query == null ||
            normalizeSearchText(book.name) != normalizeSearchText(query));
  }

  /// 藏起這一筆；同頁看得出它連到外站時，同書源連到那個網站的一起藏。
  /// 存好了回傳收回這一次的動作（連一起藏的都放出來），沒存成是 null。
  Future<Future<bool> Function()?> hide(SearchBook book) async {
    final keys = BookListEntry.keysOf(book);
    final whole =
        book is BookListEntry &&
        book.site == BookSite.outside &&
        keys.site.isNotEmpty;
    final added = whole ? keys.site : keys.hide;
    late bool hadAdded;
    late bool hadShow;
    final saved = await _change((choices) {
      hadAdded = !choices.add(added);
      hadShow = choices.remove(keys.show);
    });
    if (!saved) return null;
    return () => _change((choices) {
      if (!hadAdded) choices.remove(added);
      if (hadShow) choices.add(keys.show);
    });
  }

  /// 放回只放這一筆，同站其餘廣告仍然藏著。
  Future<bool> restore(SearchBook book) => _change((choices) {
    final keys = BookListEntry.keysOf(book);
    choices.remove(keys.hide);
    choices.add(keys.show);
  });

  /// 依點按順序寫，寫失敗時不換掉畫面上的書，讓讀者可以再按一次。
  Future<bool> _change(void Function(Set<String> choices) apply) =>
      _writes.synchronized(() async {
        final prefs = _prefs;
        if (prefs == null) return false;
        // 還原備份、同步會直接寫偏好；先讀最新的，才不會用舊的一份蓋掉。
        _reload();
        final next = {..._choices};
        apply(next);
        if (setEquals(next, _choices)) return true;
        const key = PreferKey.hiddenBooks;
        final values = next.toList();
        final previous = prefs.get(key);
        try {
          if (await prefs.setStringList(key, values)) {
            _reload();
            return true;
          }
        } catch (_) {
          // 和回傳 false 一樣，還原偏好快取。
        }
        // 偏好先改記憶體再寫磁碟。失敗時不讓沒存成的紀錄進入下次同步，
        // 這段時間其他地方套用了新值就不動。
        if (prefs.get(key) case final List saved
            when listEquals(saved, values)) {
          try {
            if (previous is List<String>) {
              await prefs.setStringList(key, previous);
            } else {
              await prefs.remove(key);
            }
          } catch (_) {
            return false;
          }
        }
        return false;
      });
}
