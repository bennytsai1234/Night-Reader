import 'package:flutter/foundation.dart';

import '../ai_repair/ai_chat_client.dart';
import '../ai_repair/ai_repair_secrets.dart';
import '../models/search/ai_find_record.dart';
import '../models/search/search_book.dart';
import '../network/secret_text.dart';

/// 找書暫停、補條件與歷史共用。登入值可能在一輪工具執行完才知道，
/// 寫出時要用當下的清單再遮一次，不能改到書庫給的原書或原對話。
class AiFindPrivacy {
  AiFindPrivacy(this._secrets);

  final Set<String> _secrets;

  /// 每個秘密在文字裡可能長的樣子。一份存檔有幾千段字，每段重算一次會佔住
  /// 主執行緒。
  late final Set<String> _forms = {
    for (final secret in _secrets) ...secretForms(secret),
  }..remove('');

  /// 這一份遮的正好是 [secrets]。
  bool hides(Set<String> secrets) => setEquals(_secrets, secrets);

  /// 遮過的結果。每一輪都要再遮一次的書名、簡介與工具結果是同一段字，不重算。
  final Map<String, String> _seen = {};

  String text(String value) =>
      _forms.isEmpty ? value : _seen[value] ??= _mask(value);

  String _mask(String value) =>
      _mayHold(value) ? redactAiRepairSecrets(value, _secrets) : value;

  /// 一定不含秘密的（幾乎每一段）不必走整套遮蔽。網址跳脫的大小寫可能和
  /// [_forms] 不同，有百分號的照走。
  bool _mayHold(String value) =>
      _forms.any((form) => value.contains(form.contains('%') ? '%' : form));

  /// 網址和變數要原樣才能交給書源。不能保留的略去，不能用遮過的網址
  /// 抓書或用另一個書源代替。書和主書源對不起來就只保留原來的編號。
  Map<String, Object?>? _card(Map<String, Object?> data) {
    final result = <String, Object?>{};
    for (final MapEntry(:key, :value) in data.entries) {
      if (value is! String) {
        result[key] = value;
        continue;
      }
      final safe = text(value);
      if (safe != value) {
        switch (key) {
          case 'bookUrl' || 'origin':
            return null;
          case 'coverUrl' || 'tocUrl' || 'variable':
            continue;
        }
      }
      result[key] = safe;
    }
    return result;
  }

  /// 接續要能安全地請書源開書，報告只需保留讀者看到的資料。連結若含
  /// 登入值，仍照原順序顯示書名和理由，不能拿改過的網址去開另一本。
  SearchBook _reportBook(SearchBook book) {
    final data = _card(book.toJson());
    if (data != null) {
      // 補來的封面不在 toJson 裡，沒含登入值的照帶。
      final copy = SearchBook.fromJson(data);
      if (book.cover case final cover?
          when text(cover.url) == cover.url &&
              text(cover.origin) == cover.origin) {
        copy.cover = cover;
      }
      return copy;
    }
    String? masked(String? value) => value == null ? null : text(value);
    return SearchBook(
      bookUrl: '',
      origin: '',
      name: text(book.name),
      author: masked(book.author),
      kind: masked(book.kind),
      type: book.type,
      wordCount: masked(book.wordCount),
      originName: masked(book.originName),
    );
  }

  List<AiFindPick> picks(List<AiFindPick> items) {
    if (_secrets.isEmpty) return items;
    return [
      for (final item in items)
        (book: _reportBook(item.book), reason: text(item.reason)),
    ];
  }

  Map<String, Object?> _candidate(Map<String, Object?> item) {
    final reserved = {'id': item['id']};
    if (item['book'] case final Map<String, Object?> book) {
      final card = _card(book);
      if (card == null) return reserved;
      return {
        ...item,
        'book': card,
        // 封面另記在這一欄，含登入值就不存。
        if (item['cover'] case [final String url, final String origin])
          'cover': text(url) == url && text(origin) == origin
              ? [url, origin]
              : null,
        if (item['origins'] case final List<Object?> origins)
          'origins': [
            for (final entry in origins)
              if (entry case [final String url, final String label]
                  when text(url) == url)
                [url, text(label)],
          ],
        if (item['detail'] case final Map<String, Object?> detail)
          'detail': _card(detail),
      };
    }
    return reserved;
  }

  /// 發現頁也是按序編號，拿掉網址後留在原位，避免後面的書源遞補。
  Map<String, Object?> agent(Map<String, Object?> data) => _secrets.isEmpty
      ? data
      : {
          ...data,
          if (data['books'] case final List<Object?> books)
            'books': [
              for (final item in books.whereType<Map<String, Object?>>())
                _candidate(item),
            ],
          if (data['exploreSources'] case final List<Object?> sources)
            'exploreSources': [
              for (final item in sources.whereType<Map<String, Object?>>())
                if (item case {
                  'name': final String name,
                  'url': final String url,
                })
                  {
                    ...item,
                    'name': text(name),
                    'url': text(url) == url ? url : '',
                  },
            ],
        };

  /// 對話內有成對的工具回執、簽章與服務專用欄位，交由共用的對話處理，不在
  /// 整串 JSON 上換字。
  AiMessage message(AiMessage message, {required bool dropThinking}) =>
      message.hiding(_secrets, dropThinking: dropThinking);

  /// 記著的工具參數（鍵）與次數或上次結果（值）。
  Map<String, V> keyed<V>(Map<String, V> map) => {
    for (final MapEntry(:key, :value) in map.entries)
      text(key): value is String ? text(value) as V : value,
  };

  /// 進度裡對話與工具狀態以外的各欄；不改 [data]，回傳另一份。
  Map<String, Object?> head(Map<String, Object?> data) => {
    ...data,
    for (final key in ['description', 'serviceLabel'])
      if (data[key] case final String value) key: text(value),
    if (data['avoid'] case final List<Object?> avoid)
      'avoid': avoid.whereType<String>().map(text).toList(),
    if (data['rounds'] case final List<Object?> rounds)
      'rounds': [
        for (final row in rounds.whereType<Map<String, Object?>>())
          {
            ...row,
            for (final key in ['title', 'detail'])
              if (row[key] case final String value) key: text(value),
          },
      ],
  };
}
