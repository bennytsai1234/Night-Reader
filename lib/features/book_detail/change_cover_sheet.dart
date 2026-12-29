import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/discard_changes_scope.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/book_asset_cleanup.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'change_cover_provider.dart';
import 'book_detail_provider.dart';
import 'widgets/cover/cover_header.dart';
import 'widgets/cover/cover_grid_item.dart';
import 'widgets/cover/cover_manual_input.dart';

/// 套用一張封面：套用中忽略其他點選；成功時關閉面板（面板已不是最上層就
/// 不 pop，避免把詳情頁也關掉），失敗時顯示原因。面板裡三種來源共用；
/// [origin] 是給這張封面的書源（自己貼網址、從相簿選的沒有）。
Future<bool> applyCoverFromSheet(
  BuildContext context,
  String url, {
  String? origin,
  Future<Uint8List?>? displayed,
}) async {
  final detail = context.read<BookDetailProvider>();
  final outcome = await context.read<ChangeCoverProvider>().runApplying(
    () async =>
        detail.updateCover(url, origin: origin, displayed: await displayed),
  );
  if (outcome == null) return false;
  if (context.mounted) {
    if (outcome.success) {
      if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
    } else {
      AppNotice.of(context).show(outcome.message);
    }
  }
  return outcome.success;
}

class ChangeCoverSheet extends StatefulWidget {
  final String bookName;
  final String author;
  final AppPermissionService? permissionService;
  const ChangeCoverSheet({
    super.key,
    required this.bookName,
    required this.author,
    this.permissionService,
  });

  @override
  State<ChangeCoverSheet> createState() => _ChangeCoverSheetState();
}

class _ChangeCoverSheetState extends State<ChangeCoverSheet> {
  /// 這塊面板的滑入動畫，播完才讀存過的封面、開始搜尋。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.enteredAndDrawn(context);
  }

  // 每次開面板一個新的 provider：不會帶著上一本書的封面或還在跑的搜尋。
  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
    create: (_) =>
        ChangeCoverProvider(entrance: _entrance)
          ..init(widget.bookName, widget.author),
    child: _ChangeCoverSheetBody(
      bookName: widget.bookName,
      author: widget.author,
      permissionService: widget.permissionService,
    ),
  );
}

class _ChangeCoverSheetBody extends StatefulWidget {
  final String bookName;
  final String author;
  final AppPermissionService? permissionService;
  const _ChangeCoverSheetBody({
    required this.bookName,
    required this.author,
    this.permissionService,
  });
  @override
  State<_ChangeCoverSheetBody> createState() => _ChangeCoverSheetBodyState();
}

class _ChangeCoverSheetBodyState extends State<_ChangeCoverSheetBody> {
  final TextEditingController _urlController = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  late final AppPermissionService _permissionService =
      widget.permissionService ?? AppPermissionService();

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final allowed = await _permissionService.requestPhotoLibraryIfNeeded();
      if (!allowed) {
        if (mounted) {
          AppNotice.of(context).show(
            '沒有相簿權限，不能選圖片',
            action: (
              label: '去設定',
              onPressed: () =>
                  unawaited(_permissionService.openSystemSettings()),
            ),
          );
        }
        return;
      }
      final image = await _picker.pickImage(source: ImageSource.gallery);
      if (image == null || !mounted) return;
      final detail = context.read<BookDetailProvider>();
      if (await applyCoverFromSheet(context, Uri.file(image.path).toString())) {
        await BookAssetCleanup.releasePickerCopy(image.path, detail.book);
      }
    } catch (e) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('選取圖片', e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return ValueListenableBuilder(
      valueListenable: _urlController,
      builder: (context, value, child) => DiscardChangesScope(
        dirty: value.text.isNotEmpty,
        blocked: context.select<ChangeCoverProvider, bool>((p) => p.isApplying),
        child: child!,
      ),
      child: Container(
        height: (MediaQuery.sizeOf(context).height - keyboard) * 0.8,
        decoration: BoxDecoration(
          color: chrome.groupedBackground,
          borderRadius: AppRadius.topSheetXl,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CoverHeader(bookName: widget.bookName, author: widget.author),
              Expanded(child: _buildCoverGrid()),
              CoverManualInput(
                urlController: _urlController,
                onPickImage: _pickImage,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 每張封面的那一格；同一張一直沿用，新封面排進來時其他的不重建。
  final _tiles = Expando<Widget>();

  Widget _buildCoverGrid() {
    return Selector<
      ChangeCoverProvider,
      ({List<AggregatedSearchBook> covers, int count, bool searching})
    >(
      // 找到的封面加進同一份清單，另外看張數。每搜完一個書源都會通知，沒有
      // 新封面就不必重建。
      selector: (_, p) =>
          (covers: p.covers, count: p.covers.length, searching: p.isSearching),
      builder: (context, shown, _) {
        final covers = shown.covers;
        // 讀存過的封面時照樣畫格子：第一格「恢復預設」一開始就在，讀到的
        // 封面接著排上去，各自淡入（頁首寫「正在載入封面…」）。
        if (shown.count == 0 && !shown.searching) {
          return Center(
            child: UiText(
              '未找到相關封面',
              style: AppTextStyles.bodyBase.copyWith(
                color: AppChrome.of(context).sectionText,
              ),
            ),
          );
        }
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(
            AppGrouped.margin,
            AppSpacing.lg,
            AppGrouped.margin,
            AppSpacing.sm,
          ),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            childAspectRatio: 0.65,
            crossAxisSpacing: 12,
            mainAxisSpacing: 16,
          ),
          itemCount: shown.count,
          itemBuilder: (_, index) => _tiles[covers[index]] ??= CoverGridItem(
            key: ObjectKey(covers[index]),
            result: covers[index],
          ),
        );
      },
    );
  }
}
