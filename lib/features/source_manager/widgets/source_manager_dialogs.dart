import 'package:flutter/material.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../source_debug_page.dart';
import 'source_check_status_bar.dart'
    show sourceCheckPausedText, sourceCheckSettlingText;
import '../source_manager_provider.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

class SourceManagerDialogs {
  /// 校驗詳情：底部面板上面是進度與狀態，下面是日誌；頁首右邊在校驗中或
  /// 暫停時是「結束校驗」，結束後有出問題的書源時是「複製診斷」。
  static void showCheckLog(
    BuildContext context,
    SourceManagerProvider provider,
  ) {
    AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => AnimatedBuilder(
        // 正在暫停時按結束、暫停好了，校驗服務都不會通知。
        animation: Listenable.merge([provider.checkService, provider]),
        builder: (sheetContext, _) {
          final service = provider.checkService;
          final logs = service.logs;
          final chrome = AppChrome.of(sheetContext);
          final phase = provider.sourceCheckPhase;
          final settlingText = sourceCheckSettlingText(phase);
          final paused = phase == null ? provider.pausedCheck.plan : null;
          final progress = '進度 ${service.currentCount}/${service.totalCount}';
          final Widget? trailing = phase != null || paused != null
              ? GlassTextButton(
                  label: '結束校驗',
                  destructive: true,
                  onPressed: phase == WorkPhase.ending
                      ? null
                      : provider.endSourceCheck,
                )
              : service.lastReport.affectedCount > 0
              ? GlassTextButton(
                  label: '複製診斷',
                  onPressed: () => _copyCheckDiagnostics(sheetContext, service),
                )
              : null;
          return AppBottomSheet(
            title: '校驗詳情',
            trailing: trailing,
            children: [
              GroupedSection(
                margin: EdgeInsets.zero,
                topGap: AppSpacing.md,
                children: [
                  GroupedRow(
                    title: phase != null
                        ? settlingText ?? progress
                        : paused != null
                        ? sourceCheckPausedText(paused)
                        : service.lastReport.stopped
                        ? '已結束'
                        : '已完成',
                    // 還沒停好、暫停中時，服務的那一句是上一步的（正在校驗哪
                    // 一個、已結束的摘要），對不上標題。
                    subtitle: settlingText != null
                        ? progress
                        : paused != null || service.statusMsg.isEmpty
                        ? null
                        : service.statusMsg,
                    maxSubtitleLines: 3,
                    showChevron: false,
                  ),
                  GroupedRow(
                    title: '校驗設定',
                    subtitle: service.config.summary,
                    maxSubtitleLines: 3,
                    showChevron: false,
                  ),
                ],
              ),
              GroupedSection(
                margin: EdgeInsets.zero,
                children: [
                  SizedBox(
                    height: MediaQuery.sizeOf(sheetContext).height * 0.45,
                    child: logs.isEmpty
                        ? Center(
                            child: UiText(
                              '目前還沒有校驗日誌',
                              style: AppTextStyles.bodyBase.copyWith(
                                color: chrome.sectionText,
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(AppSpacing.md),
                            itemCount: logs.length,
                            separatorBuilder: (_, _) => Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.sm,
                              ),
                              child: Container(
                                height: AppGlass.hairline,
                                color: chrome.separator,
                              ),
                            ),
                            // 日誌照崩潰日誌頁：等寬小字，欄位才對得齊。
                            itemBuilder: (context, index) {
                              final entry = logs[index];
                              return SelectableText(
                                '${entry.formattedTime} ${entry.message}',
                                style: AppTextStyles.labelSm.copyWith(
                                  fontFamily: 'monospace',
                                  height: 1.45,
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  /// 複製最近一次校驗的診斷（`SourceCheckDiagnostics`）：每個出問題的
  /// 書源沒截斷的錯誤、實際執行的 JS、請求與網站的回應。
  static Future<void> _copyCheckDiagnostics(
    BuildContext context,
    CheckSourceService checkService,
  ) async {
    final notices = AppNotice.of(context);
    try {
      final text = await checkService.diagnostics.read();
      if (text.isEmpty) {
        notices.show('這次校驗沒有診斷');
        return;
      }
      await Clipboard.setData(ClipboardData(text: text));
      notices.show('已複製校驗診斷');
    } catch (error, stackTrace) {
      notices.show(failureMessage('複製校驗診斷', error, stackTrace));
    }
  }

  static Future<void> showCheckConfigDialog(
    BuildContext context,
    SourceManagerProvider provider, {
    bool checkAll = false,
  }) async {
    final targetCount = checkAll
        ? provider.totalSourceCount
        : provider.selectedUrls.length;
    if (targetCount == 0) {
      return;
    }

    final initial = provider.checkConfig.normalized();

    var checkSearch = initial.checkSearch;
    var checkDiscovery = initial.checkDiscovery;
    var checkInfo = initial.checkInfo;
    var checkCategory = initial.checkCategory;
    var checkContent = initial.checkContent;
    String? timeoutError;
    final pageContext = context;

    Future<void> start(
      BuildContext dialogContext,
      StateSetter setState,
      TextEditingController keywordController,
      TextEditingController timeoutController,
    ) async {
      final timeoutSeconds = int.tryParse(timeoutController.text);
      if (timeoutSeconds == null || timeoutSeconds < 1) {
        setState(() => timeoutError = '超時秒數至少要 1 秒');
        return;
      }

      final config = SourceCheckConfig(
        keyword: keywordController.text,
        timeoutSeconds: timeoutSeconds,
        checkSearch: checkSearch,
        checkDiscovery: checkDiscovery,
        checkInfo: checkInfo,
        checkCategory: checkCategory,
        checkContent: checkContent,
      ).normalized();

      Navigator.pop(dialogContext);
      try {
        if (checkAll) {
          await provider.checkAllSources(config: config);
        } else {
          await provider.checkSelectedSources(config: config);
        }
      } catch (error) {
        if (pageContext.mounted) {
          AppNotice.of(pageContext).show(failureMessage('校驗啟動', error));
        }
      }
    }

    await AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => TextControllersScope(
        initialTexts: [initial.keyword, initial.timeoutSeconds.toString()],
        builder: (sheetContext, fields) => StatefulBuilder(
          builder: (sheetContext, setState) {
            final [keywordController, timeoutController] = fields;
            final summary = SourceCheckConfig(
              keyword: keywordController.text,
              timeoutSeconds:
                  int.tryParse(timeoutController.text) ??
                  initial.timeoutSeconds,
              checkSearch: checkSearch,
              checkDiscovery: checkDiscovery,
              checkInfo: checkInfo,
              checkCategory: checkCategory,
              checkContent: checkContent,
            ).normalized().summary;
            return AppBottomSheet(
              dirty:
                  keywordController.text != initial.keyword ||
                  timeoutController.text != initial.timeoutSeconds.toString() ||
                  checkSearch != initial.checkSearch ||
                  checkDiscovery != initial.checkDiscovery ||
                  checkInfo != initial.checkInfo ||
                  checkCategory != initial.checkCategory ||
                  checkContent != initial.checkContent,
              title: checkAll
                  ? '校驗全部 $targetCount 個書源'
                  : '校驗選中的 $targetCount 個書源',
              trailing: GlassTextButton(
                label: '開始',
                emphasized: true,
                onPressed: () => start(
                  sheetContext,
                  setState,
                  keywordController,
                  timeoutController,
                ),
              ),
              children: [
                GroupedSection(
                  margin: EdgeInsets.zero,
                  topGap: AppSpacing.md,
                  children: [
                    GroupedTextFieldRow(
                      label: '關鍵字',
                      controller: keywordController,
                      // 底下的設定摘要含關鍵字，輸入時跟著更新。
                      onChanged: (_) => setState(() {}),
                    ),
                    GroupedTextFieldRow(
                      label: '單步超時',
                      controller: timeoutController,
                      keyboardType: TextInputType.number,
                      hintText: '秒，至少 1',
                      errorText: timeoutError,
                      onChanged: (_) => setState(() => timeoutError = null),
                    ),
                  ],
                ),
                GroupedSection(
                  margin: EdgeInsets.zero,
                  children: [
                    // 搜尋與發現至少留一個。
                    GroupedSwitchRow(
                      title: '搜尋',
                      value: checkSearch,
                      onChanged: (value) => setState(() {
                        checkSearch = value;
                        if (!checkSearch && !checkDiscovery) {
                          checkDiscovery = true;
                        }
                      }),
                    ),
                    GroupedSwitchRow(
                      title: '發現',
                      value: checkDiscovery,
                      onChanged: (value) => setState(() {
                        checkDiscovery = value;
                        if (!checkSearch && !checkDiscovery) {
                          checkSearch = true;
                        }
                      }),
                    ),
                    GroupedSwitchRow(
                      title: '詳情',
                      value: checkInfo,
                      onChanged: (value) => setState(() {
                        checkInfo = value;
                        if (!checkInfo) {
                          checkCategory = false;
                          checkContent = false;
                        }
                      }),
                    ),
                    // 依賴上一層的開關，上一層關掉時藏起來（ADR 0009）。
                    if (checkInfo)
                      GroupedSwitchRow(
                        title: '目錄',
                        value: checkCategory,
                        onChanged: (value) => setState(() {
                          checkCategory = value;
                          if (!checkCategory) checkContent = false;
                        }),
                      ),
                    if (checkInfo && checkCategory)
                      GroupedSwitchRow(
                        title: '正文',
                        value: checkContent,
                        onChanged: (value) =>
                            setState(() => checkContent = value),
                      ),
                    GroupedRow(
                      title: '這次會校驗',
                      subtitle: summary,
                      maxSubtitleLines: 3,
                      showChevron: false,
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 清除校驗標記：不給網址是清全部書源，先確認；選中的書源直接清。
  static Future<void> clearCheckMarks(
    BuildContext context,
    SourceManagerProvider provider, {
    Set<String>? urls,
  }) async {
    if (urls == null) {
      final confirmed = await showAppConfirm(
        context: context,
        title: '清除所有校驗標記？',
        message: '失效標記與錯誤註解會清掉，回到可用。',
        confirmLabel: '清除',
      );
      if (!confirmed) return;
    }
    try {
      final affected = await provider.clearCheckMarks(urls);
      if (context.mounted) {
        AppNotice.of(context).show('已清除 $affected 個書源的校驗標記');
      }
    } catch (error) {
      if (context.mounted) {
        AppNotice.of(context).show(failureMessage('清除校驗標記', error));
      }
    }
  }

  /// 「按標籤刪除」：列出書源身上的標籤，勾了哪幾個，帶任一個的書源都刪掉。
  static Future<void> confirmDeleteByTags(
    BuildContext context,
    SourceManagerProvider provider,
  ) async {
    final chosen = await pickSourceTagsToDelete(context, provider);
    if (chosen == null || chosen.urls.isEmpty) return;
    try {
      final affected = await provider.deleteSourcesWithTags(chosen);
      if (context.mounted) {
        AppNotice.of(context).show('已刪除 $affected 個書源');
      }
    } catch (error) {
      if (context.mounted) {
        AppNotice.of(context).show(failureMessage('刪除', error));
      }
    }
  }

  /// 除錯前問關鍵字，書源管理的長按與書源編輯共用（同 Legado
  /// `BookSourceDebugActivity`）：預先填書源的校驗關鍵字，沒有時「我的世界」；
  /// 輸入框下面是校驗關鍵字與第一個發現分類，點了就用它除錯（發現分類寫成
  /// `分類::網址`，除錯從發現開始）。[loadExploreKinds] 給測試換掉讀發現分類。
  static Future<void> showDebugInput(
    BuildContext context,
    BookSource source, {
    Future<List<ExploreKind>> Function(BookSource source)? loadExploreKinds,
  }) async {
    String? inputError;
    final pageContext = context;
    final checkKey = source.ruleSearch?.checkKeyWord?.trim() ?? '';
    final firstExploreKind = source.hasExploreUrl
        ? _firstExploreKind(source, loadExploreKinds)
        : null;
    await showStatefulAppAlert<void>(
      context: context,
      fieldTexts: [checkKey.isEmpty ? '我的世界' : checkKey],
      builder: (dialogContext, setDialogState, fields) {
        void start(String debugKey) {
          Navigator.pop(dialogContext);
          Navigator.push(
            pageContext,
            MaterialPageRoute(
              builder: (c) =>
                  SourceDebugPage(source: source, debugKey: debugKey),
            ),
          );
        }

        void confirm() {
          final debugKey = fields.single.text.trim();
          if (debugKey.isEmpty) {
            setDialogState(() => inputError = '請輸入除錯關鍵字或 URL');
            return;
          }
          start(debugKey);
        }

        return AppAlert<bool>(
          title: '輸入除錯關鍵字',
          onAction: (confirmed) =>
              confirmed ? confirm() : Navigator.pop(dialogContext),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AlertTextField(
                controller: fields.single,
                autofocus: true,
                hintText: '搜尋詞或 URL',
                errorText: inputError,
                onChanged: (_) {
                  if (inputError != null) {
                    setDialogState(() => inputError = null);
                  }
                },
                onSubmitted: (_) => confirm(),
              ),
              _DebugKeyShortcuts(
                checkKey: checkKey,
                exploreKind: firstExploreKind,
                onPick: start,
              ),
            ],
          ),
          actions: const [
            AppAlertAction(label: '取消', value: false),
            AppAlertAction(label: '開始除錯', value: true),
          ],
        );
      },
    );
  }

  /// 第一個有網址的發現分類（同 Legado `initExploreKinds`）；讀不到或規則
  /// 出錯時沒有。
  static Future<ExploreKind?> _firstExploreKind(
    BookSource source,
    Future<List<ExploreKind>> Function(BookSource source)? load,
  ) async {
    try {
      final kinds =
          await (load ??
              (s) => BookSourceService().exploreKinds(s.exploreUrl, source: s))(
            source,
          );
      for (final kind in kinds) {
        if (kind.title.startsWith('ERROR:')) return null;
        if (kind.url?.trim().isNotEmpty ?? false) return kind;
      }
    } catch (_) {
      // 讀不到發現分類就不放這一個。
    }
    return null;
  }
}

/// 除錯關鍵字輸入框下面的捷徑：書源的校驗關鍵字、第一個發現分類。
class _DebugKeyShortcuts extends StatelessWidget {
  const _DebugKeyShortcuts({
    required this.checkKey,
    required this.exploreKind,
    required this.onPick,
  });

  final String checkKey;
  final Future<ExploreKind?>? exploreKind;
  final void Function(String debugKey) onPick;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ExploreKind?>(
      future: exploreKind,
      builder: (context, snapshot) {
        final kind = snapshot.data;
        final capsules = [
          if (checkKey.isNotEmpty)
            GlassCapsule(
              label: checkKey,
              translate: false,
              blur: false,
              tint: AppChrome.of(context).groupedBackground,
              onTap: () => onPick(checkKey),
            ),
          if (kind != null)
            GlassCapsule(
              label: kind.title,
              icon: Icons.explore_outlined,
              translate: false,
              blur: false,
              tint: AppChrome.of(context).groupedBackground,
              onTap: () => onPick('${kind.title}::${kind.url}'),
            ),
        ];
        if (capsules.isEmpty) return const SizedBox.shrink();
        // 膠囊 34 高：上面的間隔與下面按鈕之前的空白補到 44。
        return HitSlop(
          inflate: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: HitSlop(
              inflate: const EdgeInsets.only(top: AppSpacing.xs),
              child: Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: capsules,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 問要刪帶哪些標籤的書源：底部面板裡類別、校驗標記、自己的分組各一組，
/// 每個標籤寫有幾個書源，預設都不勾；按頁首的「刪除 N 個」再確認一次。
/// 回傳確認的標籤和當時列入計數的網址，取消時是 null。
Future<SourceTagDeletion?> pickSourceTagsToDelete(
  BuildContext context,
  SourceManagerProvider provider,
) {
  final tags = provider.sourceTagCounts;
  final checkTags = provider.checkResultTags.toSet();
  final sections = <(String, List<({SourceTag tag, int count})>)>[
    (
      '類別',
      [
        for (final t in tags)
          if (t.tag.kind != null) t,
      ],
    ),
    (
      '校驗標記',
      [
        for (final t in tags)
          if (checkTags.contains(t.tag.group)) t,
      ],
    ),
    (
      '分組',
      [
        for (final t in tags)
          if (t.tag.group != null && !checkTags.contains(t.tag.group)) t,
      ],
    ),
  ];
  final selected = <SourceTag>{};
  return AppBottomSheet.showCustom<SourceTagDeletion>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setState) {
        final preview = provider.previewTagDeletion(selected);
        final count = preview.urls.length;
        Future<void> confirm() async {
          final ok = await showAppConfirm(
            context: sheetContext,
            title: '刪除 $count 個書源？',
            message: '帶任一個勾選標籤的書源都會刪除。',
            confirmLabel: '刪除',
            irreversible: true,
          );
          if (ok && sheetContext.mounted) {
            Navigator.pop(sheetContext, preview);
          }
        }

        return AppBottomSheet(
          title: '按標籤刪除',
          dirty: selected.isNotEmpty,
          trailing: GlassTextButton(
            label: count == 0 ? '刪除' : '刪除 $count 個',
            destructive: true,
            onPressed: count == 0 ? null : confirm,
          ),
          children: [
            for (final (_, rows) in sections)
              if (rows.isNotEmpty)
                GroupedSection(
                  margin: EdgeInsets.zero,
                  children: [
                    for (final row in rows)
                      GroupedCheckRow(
                        // 書源類型、校驗標記與數量是介面字，使用者的分組
                        // 名稱照原文（ADR 0066）。
                        title: switch (row.tag.kind) {
                          final kind? => sheetContext.ui(
                            '${kind.sourceLabel}：${row.count} 個',
                          ),
                          null when checkTags.contains(row.tag.group) =>
                            sheetContext.ui('${row.tag.group}：${row.count} 個'),
                          null =>
                            '${row.tag.group}${sheetContext.ui('：${row.count} 個')}',
                        },
                        translate: false,
                        exclusive: false,
                        selected: selected.contains(row.tag),
                        onTap: () => setState(
                          () => selected.contains(row.tag)
                              ? selected.remove(row.tag)
                              : selected.add(row.tag),
                        ),
                      ),
                  ],
                ),
          ],
        );
      },
    ),
  );
}
