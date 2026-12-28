import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/mine_words/mine_words.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 這些設定含自由文字。用單一對象來指定，不開放 inspect 取得內容。
List<AssistantAction> assistantLists(
  SharedPreferences prefs,
  SettingsProvider app,
) => [
  AssistantAction(
    'book_card',
    '隱藏或放回最近在搜尋或發現看過的一張書卡',
    {'action': '隱藏或放回', 'title': '書名全名', 'author': '作者全名', 'source': '書源全名'},
    _card,
    optional: const {'author', 'source'},
    preferenceKey: PreferKey.hiddenBooks,
  ),
  AssistantAction(
    'mine_word',
    '修改雷點清單的一個詞',
    {'action': '新增、刪除或修改', 'word': '讀者指定的詞', 'newWord': '修改時的新詞'},
    (args) => _mine(app, args),
    optional: const {'newWord'},
    preferenceKey: PreferKey.readerMineWords,
  ),
  for (final task in AiTaskPreference.values)
    AssistantAction(
      'preference_${task.name}',
      '設定或清空${task.title}，只在讀者明確要改平常偏好時使用',
      {'action': '設定或清空', 'text': '設定時填讀者給的偏好原文'},
      (args) => _taskPreference(prefs, task, args),
      optional: const {'text'},
      preferenceKey: task.key,
    ),
];

AssistantPlan _stop(String reason) =>
    AssistantPlan.answer(AssistantResult.stopped(reason));

AssistantPlan _taskPreference(
  SharedPreferences prefs,
  AiTaskPreference task,
  AssistantArgs args,
) {
  final action = args['action'];
  final text = args['text'];
  if (action != '設定' && action != '清空' || (action == '設定') != (text != null)) {
    throw const FormatException('請指定設定偏好或清空偏好');
  }
  final before = task.read(prefs);
  final next = aiPreferenceText(text ?? '');
  if (before == next) return _stop('偏好沒有變動');
  Future<void> write(String from, String to) async {
    if (task.read(prefs) != from) throw const FormatException('偏好已變動，沒有覆寫');
    await task.write(prefs, to);
    if (task.read(prefs) != to) throw StateError('儲存失敗');
  }

  return AssistantPlan(
    () async {
      await write(before, next);
      return AssistantResult(
        '已$action${task.title}',
        undo: () => write(next, before),
      );
    },
    impact: before.isEmpty
        ? null
        : (
            action: next.isEmpty ? '清空' : '覆寫',
            message: '${task.title}${next.isEmpty ? '' : '\n$next'}',
            irreversible: false,
          ),
  );
}

AssistantPlan _mine(SettingsProvider app, AssistantArgs args) {
  final action = args['action']!;
  final word = args['word']!;
  final newWord = args['newWord'];
  if (!['新增', '刪除', '修改'].contains(action) ||
      (action == '修改') != (newWord != null)) {
    throw const FormatException('請指定要新增、刪除或修改的雷點');
  }
  final before = app.mineWords;
  final normalized = MineWords.normalize(word);
  final matches = before.where((w) => MineWords.normalize(w) == normalized);
  if (action == '新增' ? matches.isNotEmpty : matches.length != 1) {
    return _stop(action == '新增' ? '已在雷點清單中' : '請在雷點清單核對要改的詞');
  }
  final original = matches.firstOrNull;
  final next = action == '新增' ? word : newWord ?? '';
  if (next.isNotEmpty && app.hasMineWord(next, except: original)) {
    return _stop('已在雷點清單中');
  }
  return AssistantPlan(
    () async {
      if (!listEquals(app.mineWords, before) ||
          !await app.changeMineWord(next, original: original)) {
        return const AssistantResult.stopped('雷點清單已變動');
      }
      final after = app.mineWords;
      return AssistantResult(
        '已$action雷點',
        undo: () async {
          if (!listEquals(app.mineWords, after) ||
              !await app.changeMineWord(
                original ?? '',
                original: next.isEmpty ? null : next,
                position: original == null ? null : before.indexOf(original),
              )) {
            throw StateError('雷點清單已變動');
          }
        },
      );
    },
    impact: original == null
        ? null
        : (
            action: action,
            message: '雷點「$original」${next.isEmpty ? '' : ' → 「$next」'}',
            irreversible: false,
          ),
  );
}

AssistantPlan _card(AssistantArgs args) {
  final action = args['action']!;
  if (action != '隱藏' && action != '放回') throw const FormatException('請選擇隱藏或放回');
  final hide = action == '隱藏';
  final choices = HiddenBooks.current;
  final title = normalizeSearchText(args['title']!);
  final author = args['author'] == null
      ? null
      : normalizeSearchText(args['author']!);
  final source = args['source'];
  final matches = choices.recent.where(
    (card) =>
        normalizeSearchText(card.title) == title &&
        (author == null || normalizeSearchText(card.author ?? '') == author) &&
        (source == null || card.source == source),
  );
  if (matches.isEmpty) return _stop('請先在搜尋或發現載入這張書卡');
  if (matches.length != 1) return _stop('有多張同名書卡，請指定作者與書源');
  final card = matches.single;
  if (choices.hidesCard(card) == hide) return _stop('這張書卡已$action');
  return AssistantPlan(
    () async {
      if (matches.length != 1 ||
          card != matches.single ||
          choices.hidesCard(card) == hide) {
        return const AssistantResult.stopped('書卡已變動');
      }
      final undo = await choices.changeCard(card, hide: hide);
      if (undo == null) return const AssistantResult.stopped('書卡儲存失敗');
      return AssistantResult(
        '已$action《${card.title}》',
        undo: () async {
          if (choices.hidesCard(card) != hide || !await undo()) {
            throw StateError('書卡已變動');
          }
        },
      );
    },
    impact: hide && card.wholeSite
        ? (
            action: '隱藏',
            message: '《${card.title}》和同一書源裡連到同一外站的書卡都會隱藏。',
            irreversible: false,
          )
        : null,
  );
}
