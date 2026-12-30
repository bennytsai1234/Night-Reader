import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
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
import 'package:night_reader/shared/widgets/lists/hidden_first_frame.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';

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

class _ChangeCoverSheetBodyState extends State<_ChangeCoverSheetBody>
    with HiddenFirstFrame {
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
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final compact = AppBottomSheet.isCompact(media);
    // 放不下時叫出鍵盤，鍵盤上方全部用上。
    final height = compact && keyboard > 0
        ? AppBottomSheet.compactMaxHeight(context)
        : (media.size.height - keyboard) * 0.8;
    final header = CoverHeader(
      bookName: widget.bookName,
      author: widget.author,
    );
    return ValueListenableBuilder(
      valueListenable: _urlController,
      builder: (context, value, child) => DiscardChangesScope(
        dirty: value.text.isNotEmpty,
        blocked: context.select<ChangeCoverProvider, bool>((p) => p.isApplying),
        child: child!,
      ),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: chrome.groupedBackground,
          borderRadius: AppRadius.topSheetXl,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 矮的面板把頁首放進清單，和封面一起捲。
              if (!compact || firstFrameHidden) header,
              // 面板還在畫面外的那一格先建頁首，其餘下一格補（ADR 0037 策略一）。
              if (!firstFrameHidden) ...[
                Expanded(child: _buildCovers(compact ? header : null)),
                CoverManualInput(
                  urlController: _urlController,
                  onPickImage: _pickImage,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 每張封面的那一格；同一張一直沿用，新封面排進來時其他的不重建。
  final _tiles = Expando<Widget>();

  /// 存過的封面一次讀到很多張時，分幾幀建，建完才一起露出來（ADR 0037
  /// 策略一）。
  final _newTiles = RowBatch(first: 3, perFrame: 3);

  /// 正在建的那一批能不能畫了；一張張搜到的馬上畫。
  ValueNotifier<bool> _painted = ValueNotifier(true);
  int _count = 1;

  void _addTiles(int count) {
    final added = count - _count;
    _count = count;
    if (added <= _newTiles.first || !_painted.value) return;
    final painted = _painted = ValueNotifier(false);
    unawaited(_paintTogether(painted));
  }

  Future<void> _paintTogether(ValueNotifier<bool> painted) async {
    for (var left = await _newTiles.begin(); left > 0; left--) {
      await SchedulerBinding.instance.endOfFrame;
    }
    painted.value = true;
  }

  /// 封面格子；[header] 不是 null 時接在它下面一起捲。
  Widget _buildCovers(Widget? header) => CustomScrollView(
    slivers: [
      if (header != null) SliverToBoxAdapter(child: header),
      _buildCoverGrid(),
    ],
  );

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
          return SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: UiText(
                '未找到相關封面',
                style: AppTextStyles.bodyBase.copyWith(
                  color: AppChrome.of(context).sectionText,
                ),
              ),
            ),
          );
        }
        _addTiles(shown.count);
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppGrouped.margin,
            AppSpacing.lg,
            AppGrouped.margin,
            AppSpacing.sm,
          ),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              childAspectRatio: 0.65,
              crossAxisSpacing: 12,
              mainAxisSpacing: 16,
            ),
            itemCount: shown.count,
            itemBuilder: (_, index) => _tiles[covers[index]] ??= LaterRow(
              key: ObjectKey(covers[index]),
              batch: _newTiles,
              // 格子的大小由清單給。
              height: 0,
              child: ValueListenableBuilder(
                valueListenable: _painted,
                builder: (_, painted, child) =>
                    PaintedWhen(shown: painted, child: child),
                child: CoverGridItem(result: covers[index]),
              ),
            ),
          ),
        );
      },
    );
  }
}
