import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 開 App 進場播完、畫面靜止時，先把搜尋頁一打開就看得到的字排過一次。
///
/// 引擎第一次排一段字要找字型、選字形，之後同樣的字直接取用；全部擠在推入的
/// 頭兩格才第一次排，這兩格就超時（ADR 0036、0037：重工作在靜止時先做）。
/// 只是先排過，不留任何元件；字級、字型之後換了，頂多和沒排過一樣。
abstract final class SearchTextWarmup {
  /// 第一個畫面放得下幾列紀錄。
  static const int _rows = 14;

  /// 搜尋框裡的提示字，與窄手機上換成的那一句。
  static const List<String> _hints = ['搜尋書名或作者', '書名或作者'];

  /// [finds] 是過去的找書，[keywords] 是搜尋紀錄，照搜尋頁的順序。
  static Future<void> run({
    required List<String> finds,
    required List<String> keywords,
  }) async {
    if (rootNavigatorKey.currentContext == null) return;
    final rows = [
      for (final find in finds)
        GroupedRow(
          title: find,
          translateTitle: false,
          maxTitleLines: 1,
          leading: const Icon(Icons.auto_awesome_outlined, size: 20),
          onTap: () {},
        ),
      for (final keyword in keywords)
        GroupedRow(
          title: keyword,
          translateTitle: false,
          leading: const Icon(Icons.history_rounded, size: 20),
          showChevron: false,
        ),
    ].take(_rows);
    final work = <void Function(BuildContext context)>[
      (context) => GlassCapsule.measuredLabelWidth(context, '小說'),
      for (final hint in _hints)
        (context) => GroupedItemShape.textSize(
          context,
          hint,
          style: Theme.of(context).textTheme.bodyLarge!
              .merge(AppTextStyles.bodyBase.copyWith(height: 1.25)),
          maxWidth: double.infinity,
          maxLines: 1,
        ),
      for (final row in rows)
        (context) => row.skeletonShape(
          context,
          width: MediaQuery.sizeOf(context).width - AppGrouped.margin * 2,
        ),
    ];
    try {
      for (final step in work) {
        // 一格只排一段；有動畫在跑就等它播完，不和它擠同一格。
        do {
          await SchedulerBinding.instance.endOfFrame;
        } while (SchedulerBinding.instance.transientCallbackCount > 0);
        final context = _pageContext();
        if (context == null || !context.mounted) return;
        step(context);
      }
    } catch (error, stackTrace) {
      AppLog.e('預先排搜尋頁的字失敗: $error', error: error, stackTrace: stackTrace);
    }
  }

  /// 頁面裡的 context：字樣要疊在頁面的預設字樣上，字型才一樣。
  static BuildContext? _pageContext() {
    BuildContext? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget is DefaultTextStyle) {
        element.visitChildElements((child) => found = child);
        return;
      }
      element.visitChildElements(visit);
    }

    rootNavigatorKey.currentContext?.visitChildElements(visit);
    return found;
  }
}
