import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

class ImportPreviewResult {
  final List<BookSource> newSources;

  /// 檔案裡比這台新的（更新時間較晚）：預設覆蓋。
  final List<BookSource> updatedSources;

  /// 檔案裡比這台舊的：這台的多半是改過或修好的，預設不覆蓋。
  final List<BookSource> olderSources;
  final List<BookSource> unchangedSources;

  /// 分類那時這台的書源（不含規則），鍵是網址：確認匯入時拿來比出之後才改的。
  final Map<String, BookSource> existing;

  ImportPreviewResult({
    required this.newSources,
    required this.updatedSources,
    this.olderSources = const <BookSource>[],
    required this.unchangedSources,
    this.existing = const <String, BookSource>{},
  });

  int get total =>
      newSources.length +
      updatedSources.length +
      olderSources.length +
      unchangedSources.length;
}

/// 匯入書源都走這一段：解析 [json]、開匯入預覽、匯入選的、從底部提示結果。
/// 書源管理的網址、本地檔、剪貼簿，與從外部打開的檔案、連結共用（同 Legado
/// 都開 ImportBookSourceDialog）。[importer] 給了就用它寫入（書源管理寫完要
/// 重讀清單），`seen` 是預覽時看到的，照樣交給
/// [SourceImportService.importSources]；沒給是從外面匯入，寫完通知開著的書源
/// 管理重讀。解析或寫入出錯照樣丟出，由呼叫的地方提示。
Future<void> importSourcesWithPreview(
  BuildContext context,
  String json, {
  SourceImportService? service,
  Future<SourceImportCount> Function(
    List<BookSource> sources, {
    ImportPreviewResult? seen,
  })?
  importer,
}) async {
  final importService = service ?? SourceImportService();
  final notices = AppNotice.of(context);
  final parsed = await importService.parseSourcesDetailedAsync(json);
  if (!context.mounted) return;
  if (parsed.allSources.isEmpty) {
    notices.show('讀不出書源');
    return;
  }
  final preview = await importService.previewImport(parsed.allSources);
  if (!context.mounted) return;
  final chosen = await showImportPreviewSheet(context, preview);
  if (chosen == null || chosen.isEmpty) return;
  final SourceImportCount count;
  if (importer != null) {
    count = await importer(chosen, seen: preview);
  } else {
    var wrote = true;
    try {
      count = await importService.importSources(chosen, seen: preview);
      wrote = count.imported > 0;
    } finally {
      // 書源寫進去之後才併重複的：那一步出錯也已經有新書源。
      if (wrote) SourceSync.applied.value++;
    }
  }
  // 清單換新的那一幀先畫完再提示，兩件事不擠在同一幀（ADR 0037 策略一）。
  if (count.imported > 0) await WidgetsBinding.instance.endOfFrame;
  notices.show(sourceImportMessage(count));
}

/// 匯入前的底部面板：新增、覆蓋已有的各一個開關，漫畫源、有聲源各一個，
/// 預設都開著，關掉的不匯入（ADR 0051）；檔案裡比這台舊的另一個開關，預設
/// 關著（同 Legado 不預先勾「已有」）。無變化與不支援的數量寫在卡片下方。
/// 回傳確認匯入的書源；關掉面板時回傳 null。
Future<List<BookSource>?> showImportPreviewSheet(
  BuildContext context,
  ImportPreviewResult preview,
) {
  var importNew = true;
  var importUpdated = true;
  var importOlder = false;
  var importComic = true;
  var importAudio = true;
  final incoming = [
    ...preview.newSources,
    ...preview.updatedSources,
    ...preview.olderSources,
  ];
  final comicCount = incoming
      .where((s) => s.sourceKind == BookSourceKind.comic)
      .length;
  final audioCount = incoming
      .where((s) => s.sourceKind == BookSourceKind.audio)
      .length;
  bool keptKind(BookSource source) => switch (source.sourceKind) {
    BookSourceKind.comic => importComic,
    BookSourceKind.audio => importAudio,
    _ => true,
  };
  List<BookSource> chosen() => [
    if (importNew) ...preview.newSources,
    if (importUpdated) ...preview.updatedSources,
    if (importOlder) ...preview.olderSources,
  ].where(keptKind).toList();
  return AppBottomSheet.showCustom<List<BookSource>>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setState) {
        final p = preview;
        final selected = chosen();
        final selectedCount = selected.length;
        final unsupported = selected
            .where((s) => s.sourceKind == BookSourceKind.unsupported)
            .length;
        final nothing = incoming.isEmpty;
        // 跳過的與選了、以停用狀態匯入的數量，放在卡片最後幾列。
        final counts = [
          if (p.unchangedSources.isNotEmpty)
            '無變化 ${p.unchangedSources.length} 個，跳過',
          if (unsupported > 0) '夜讀不支援的（影視、文件）$unsupported 個，以停用狀態匯入',
        ];
        return AppBottomSheet(
          title: '匯入 ${p.total} 個書源',
          dirty:
              !importNew ||
              !importUpdated ||
              importOlder ||
              !importComic ||
              !importAudio,
          trailing: GlassTextButton(
            label: selectedCount == 0 ? '匯入' : '匯入 $selectedCount 個',
            emphasized: true,
            onPressed: selectedCount == 0
                ? null
                : () => Navigator.pop(sheetContext, chosen()),
          ),
          children: [
            GroupedSection(
              children: [
                if (nothing)
                  const GroupedRow(title: '沒有需要匯入的變更', showChevron: false),
                if (p.newSources.isNotEmpty)
                  GroupedSwitchRow(
                    title: '新增 ${p.newSources.length} 個',
                    value: importNew,
                    onChanged: (v) => setState(() => importNew = v),
                  ),
                if (p.updatedSources.isNotEmpty)
                  GroupedSwitchRow(
                    title: '覆蓋已有的 ${p.updatedSources.length} 個',
                    value: importUpdated,
                    onChanged: (v) => setState(() => importUpdated = v),
                  ),
                if (p.olderSources.isNotEmpty)
                  GroupedSwitchRow(
                    title: '換成檔案裡較舊的 ${p.olderSources.length} 個',
                    value: importOlder,
                    onChanged: (v) => setState(() => importOlder = v),
                  ),
                for (final count in counts)
                  GroupedRow(
                    title: count,
                    showChevron: false,
                    maxTitleLines: 2,
                  ),
              ],
            ),
            if (comicCount > 0 || audioCount > 0)
              GroupedSection(
                children: [
                  if (comicCount > 0)
                    GroupedSwitchRow(
                      title: '漫畫源 $comicCount 個',
                      value: importComic,
                      onChanged: (v) => setState(() => importComic = v),
                    ),
                  if (audioCount > 0)
                    GroupedSwitchRow(
                      title: '有聲源 $audioCount 個',
                      value: importAudio,
                      onChanged: (v) => setState(() => importAudio = v),
                    ),
                ],
              ),
          ],
        );
      },
    ),
  );
}
