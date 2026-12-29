import 'package:flutter/foundation.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// 跨頁只留比對和隱藏需要的欄位。網址、變數、簡介和網頁不留在這裡。
typedef RecentBookCard = ({
  String title,
  String? author,
  String? source,
  BookVisibilityKeys keys,
  bool wholeSite,
  bool automatic,
});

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

  // 只留最近看過的卡片供跨頁指定。未顯示的書和發現結果都不寫進搜尋快取。
  final _recent = <String, RecentBookCard>{};
  Iterable<RecentBookCard> get recent => _recent.values;

  void remember(SearchBook book, {String? query}) {
    final keys = BookListEntry.keysOf(book);
    _recent.remove(keys.hide);
    _recent[keys.hide] = (
      title: book.name,
      author: book.author,
      source: book.originName,
      keys: keys,
      wholeSite: _wholeSite(book, keys),
      automatic: _automatic(book, query),
    );
    if (_recent.length > 500) _recent.remove(_recent.keys.first);
  }

  final SharedPreferences? _prefs;
  final _writes = Lock();
  Set<String> _choices = {};
  bool get hasChoices => _choices.isNotEmpty;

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

  bool? _chosen(BookVisibilityKeys keys) {
    if (_choices.contains(keys.show)) return false;
    if (_choices.contains(keys.hide) || _choices.contains(keys.site)) {
      return true;
    }
    return null;
  }

  bool hidesCard(RecentBookCard card) => _chosen(card.keys) ?? card.automatic;

  bool hides(SearchBook book, {String? query}) =>
      (_choices.isEmpty ? null : _chosen(BookListEntry.keysOf(book))) ??
      _automatic(book, query);

  static bool _automatic(SearchBook book, String? query) =>
      book is BookListEntry &&
      book.suspicious &&
      (query == null ||
          normalizeSearchText(book.name) != normalizeSearchText(query));

  static bool _wholeSite(SearchBook book, BookVisibilityKeys keys) =>
      book is BookListEntry &&
      book.site == BookSite.outside &&
      keys.site.isNotEmpty;

  Future<Future<bool> Function()?> changeCard(
    RecentBookCard card, {
    required bool hide,
  }) => hide ? _hide(card.keys, card.wholeSite) : _restore(card.keys);

  /// 藏起這一筆；同頁看得出它連到外站時，同書源連到那個網站的一起藏。
  /// 存好了回傳收回這一次的動作（連一起藏的都放出來），沒存成是 null。
  Future<Future<bool> Function()?> hide(SearchBook book) async {
    final keys = BookListEntry.keysOf(book);
    return _hide(keys, _wholeSite(book, keys));
  }

  Future<Future<bool> Function()?> _hide(
    BookVisibilityKeys keys,
    bool whole,
  ) async {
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
  Future<bool> restore(SearchBook book) async =>
      await _restore(BookListEntry.keysOf(book)) != null;

  Future<Future<bool> Function()?> _restore(BookVisibilityKeys keys) async {
    late bool hadHide;
    late bool hadShow;
    final saved = await _change((choices) {
      hadHide = choices.remove(keys.hide);
      hadShow = !choices.add(keys.show);
    });
    if (!saved) return null;
    return () => _change((choices) {
      if (hadHide) choices.add(keys.hide);
      if (!hadShow) choices.remove(keys.show);
    });
  }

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
