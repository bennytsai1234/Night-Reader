import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';

import '../popups/app_dialogs.dart';
import '../popups/app_notice.dart';
import '../skeleton/grouped_list_skeleton.dart';
import 'grouped_list.dart';

enum _FontAction { add, remove }

/// 「外觀與主題」和「閱讀偏好」共用。兩處都能匯入；移除在 App 字型裡管理。
class AppFontPickerRow extends StatefulWidget implements GroupedSkeletonItem {
  const AppFontPickerRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.forReader = false,
    this.inUse,
  });

  final String title;
  final AppFont value;
  final ValueChanged<AppFont> onChanged;
  final bool forReader;
  final bool Function(AppFont font)? inUse;

  FontLibrary get _library => FontLibrary.instance;

  GroupedRow _row(FontStatus status, {VoidCallback? onTap, String? busy}) {
    final label = _library.nameOf(value);
    final resolved = value == AppFont.followApp ? _library.appFont : value;
    return GroupedRow(
      title: title,
      translateValue: busy != null || !value.isImported || status is FontFailed,
      value:
          busy ??
          switch (status) {
            FontDownloading(:final progress) =>
              '$label　下載中 ${(progress * 100).floor()}%',
            FontFailed() when resolved.isImported => '無法載入，跟隨手機',
            FontFailed() => '$label　下載失敗',
            FontMissing() || FontReady() => label,
          },
      showChevron: true,
      onTap: onTap,
    );
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row(_library.status(value).value).skeletonShape(context, width: width);

  @override
  State<AppFontPickerRow> createState() => _AppFontPickerRowState();
}

class _AppFontPickerRowState extends State<AppFontPickerRow> {
  FontLibrary get _library => widget._library;
  String? _busy;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    // 可能換回手機字型，先讀好，點開選單時就不用等。
    unawaited(_library.preparePhoneFont());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _library.changes,
    builder: (context, _) => ValueListenableBuilder<FontStatus>(
      valueListenable: _library.status(widget.value),
      builder: (_, status, _) =>
          widget._row(status, onTap: _busy == null ? _pick : null, busy: _busy),
    ),
  );

  AppSheetAction<Object> _choice(AppFont font) => AppSheetAction(
    label: _library.nameOf(font),
    translateLabel: !font.isImported,
    value: font,
    selected: font == widget.value,
    subtitle: switch ((font.file, _library.status(font).value)) {
      (null, _)
          when font == AppFont.system && _library.familyOf(font) == null =>
        '若和手機顯示不同，可自行匯入字型檔',
      (null, _) || (_, FontReady()) => null,
      (_, FontDownloading()) => '下載中',
      (final file?, _) => '選了會下載 ${file.sizeLabel}',
    },
  );

  Future<void> _pick() async {
    if (_opening) return;
    // 選單的說明與選了之後的字，都要先知道手機用哪一套。
    _opening = true;
    await _library.preparePhoneFont();
    _opening = false;
    if (!mounted) return;
    final imported = _library.imported;
    final picked = await showAppActionSheet<Object>(
      context: context,
      title: widget.title,
      actions: [
        if (widget.forReader) _choice(AppFont.followApp),
        for (final font in AppFont.values) _choice(font),
        for (final font in imported) _choice(font),
        const AppSheetAction(
          label: '匯入字型檔',
          subtitle: 'TTF、OTF、TTC、OTC',
          value: _FontAction.add,
        ),
        if (widget.inUse != null && imported.isNotEmpty)
          const AppSheetAction(label: '移除匯入的字型', value: _FontAction.remove),
      ],
    );
    if (!mounted || picked == null) return;
    if (picked == _FontAction.remove) {
      await _remove();
      return;
    }
    if (picked == _FontAction.add) {
      await _import();
      return;
    }
    final font = picked as AppFont;
    // 上一次下載失敗再點可以重試。先前匯入的檔案仍能載入才切換。
    if (font.isImported && _library.status(font).value is! FontReady) {
      setState(() => _busy = '載入中');
      final loaded = await _library.ensure(font);
      if (!mounted) return;
      setState(() => _busy = null);
      if (!loaded) {
        AppNotice.of(context).show('字型無法載入，請重新匯入');
        return;
      }
    }
    if (!mounted) return;
    if (font != widget.value) {
      widget.onChanged(font);
    } else if (_library.status(font).value is FontFailed) {
      await _library.ensure(font);
    }
  }

  Future<void> _import() async {
    setState(() => _busy = '匯入中');
    try {
      final path = await AppFileSelectionService.instance.pickFontPath();
      if (path == null || !mounted) return;
      final font = await _library.importFont(path, chooseFace: _chooseFace);
      if (font != null && mounted) widget.onChanged(font);
    } on FormatException catch (error) {
      if (mounted) AppNotice.of(context).show(error.message);
    } catch (error, stack) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('匯入字型', error, stack));
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<int?> _chooseFace(List<String> names) async {
    if (!mounted) return null;
    return showAppActionSheet<int>(
      context: context,
      title: '選擇要匯入的字型',
      actions: [
        for (final (index, name) in names.indexed)
          AppSheetAction(label: name, value: index, translateLabel: false),
      ],
    );
  }

  Future<void> _remove() async {
    final inUse = widget.inUse!;
    final font = await showAppActionSheet<AppFont>(
      context: context,
      title: '移除匯入的字型',
      actions: [
        for (final font in _library.imported)
          AppSheetAction(
            label: _library.nameOf(font),
            translateLabel: false,
            value: font,
            enabled: !inUse(font),
            subtitle: inUse(font) ? '使用中，請先切換字型' : null,
          ),
      ],
    );
    if (font == null || !mounted) return;
    if (!await showAppConfirm(
          context: context,
          title: '${context.ui('移除')}「${_library.nameOf(font)}」？',
          translateTitle: false,
          message: '只移除夜讀裡的副本，保留原始字型檔。',
          confirmLabel: '移除',
        ) ||
        !mounted ||
        inUse(font)) {
      return;
    }
    try {
      await _library.removeImported(font);
    } catch (error, stack) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('移除字型', error, stack));
      }
    }
  }
}
