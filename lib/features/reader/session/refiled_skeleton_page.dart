import 'dart:convert';

import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 閱讀器開著時本地書換到新檔案：正文區照開書時的網址記畫面上這一頁
/// （[ReaderSkeletonPageStore]），把它帶到書現在的網址，下次重開才找得到。
final class RefiledSkeletonPage {
  /// 換檔前的網址，與上次從那裡帶走的那一頁（還沒帶過是 null）。
  final Map<String, String?> _past = {};

  /// 書從 [from] 換到 [to]。
  void moved(String from, String to) {
    _past
      ..remove(to)
      ..[from] = null;
    carry(to);
  }

  /// 換檔前的網址下有新記的一頁就帶到 [bookUrl]；帶過、沒再變的不帶，不蓋掉
  /// 正文區重建後直接記在 [bookUrl] 的。
  void carry(String bookUrl) {
    if (_past.isEmpty || !getIt.isRegistered<SharedPreferences>()) return;
    final store = ReaderSkeletonPageStore(getIt<SharedPreferences>());
    for (final past in _past.keys.toList()) {
      final page = store.read(past);
      if (page == null) continue;
      final json = jsonEncode(page.toJson());
      if (json == _past[past]) continue;
      _past[past] = json;
      // 寫不成時裡面記日誌。
      store.write(bookUrl, page).ignore();
    }
  }
}
