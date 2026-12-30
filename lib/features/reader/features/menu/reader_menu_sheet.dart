import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/features/menu/sheet_measuring.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/hidden_first_frame.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 閱讀器內設定面板的唯一開啟入口。
///
/// 面板配色取閱讀選單配色（[ReaderMenuStyle]），面板開啟期間換風格或
/// 深淺會即時更新；設定變動時整個面板重建，內容不必各自監聽。
class ReaderMenuSheet {
  const ReaderMenuSheet._();

  /// 閱讀器裡的面板寬度：正文欄照每行字數收窄時，面板左右緣對齊正文的
  /// 左右邊（[ReaderSettingsController.menuSideFor]）。最寬和其他底部面板
  /// 一樣（[ReadableWidth.maxWidth]），正文再寬也停在那裡、置中，一列的
  /// 名稱和控制項才不會隔得太遠。
  static double widthFor(
    BuildContext context,
    ReaderSettingsController settings,
  ) {
    final width = MediaQuery.sizeOf(context).width;
    final side = settings.menuSideFor(width) ?? 0;
    return math.min(width - side * 2, ReadableWidth.maxWidth);
  }

  /// 打開時就定下寬度的面板（替換規則、換源）用的寬度限制。
  static BoxConstraints constraintsFor(
    BuildContext context,
    ReaderSettingsController settings,
  ) => BoxConstraints(maxWidth: widthFor(context, settings));

  static Future<T?> show<T>(
    BuildContext context, {
    required ReaderSettingsController settings,
    required WidgetBuilder builder,
    Color? barrierColor,
  }) {
    return AppBottomSheet.showCustom<T>(
      context: context,
      // 外層佔滿畫面寬、透明；看得到的面板在裡面照設定即時算寬度，在
      // 面板裡調每行字數時跟著正文一起變寬變窄。
      constraints: const BoxConstraints(),
      isScrollControlled: true,
      // 面板底色由下方 Material 依選單主題繪製，才能在開啟期間即時換色；
      // 分層照選單主題，不套一般面板的那一階。
      backgroundColor: Colors.transparent,
      raised: false,
      noticeTheme: ReaderMenuStyle.cardsMenuThemeOf,
      barrierColor: barrierColor,
      shape: const RoundedRectangleBorder(),
      clipBehavior: Clip.none,
      builder: (sheetContext) => GestureDetector(
        // 點面板兩側透明的地方和點遮罩一樣收起面板。
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.maybePop(sheetContext),
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) {
            final theme = ReaderMenuStyle.cardsMenuThemeOf(Theme.of(context));
            final width = widthFor(context, settings);
            final narrowed =
                settings.menuSideFor(MediaQuery.sizeOf(context).width) != null;
            return Align(
              alignment: Alignment.bottomCenter,
              heightFactor: 1,
              child: SizedBox(
                width: width,
                child: GestureDetector(
                  // 面板裡空白的地方不算點到外面。
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  child: DerivedTheme(
                    derive: ReaderMenuStyle.cardsMenuThemeOf,
                    child: Material(
                      color: theme.colorScheme.surface,
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.topSheetXl,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: DefaultTextStyle.merge(
                        style: TextStyle(color: theme.colorScheme.onSurface),
                        // 手機直拿時的寬度只是畫面寬，不往裡傳：轉成橫拿後
                        // 裡面那張才會和這張一起變寬。
                        child: SheetWidth(
                          maxWidth: narrowed ? width : ReadableWidth.maxWidth,
                          child: Builder(builder: builder),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 閱讀選單的動作面板（文字閱讀器的「進階」、漫畫閱讀器的「更多」）：和
  /// 排版面板同一種樣子，[groups] 一組一張卡片，正文不加暗。
  ///
  /// 沒選就關掉時馬上回傳 null，選單和面板一起換場；選了一項時等面板完全
  /// 收起才回傳，接著推的頁、開的下一個面板不和收起疊在同一幀（ADR 0018）。
  static Future<T?> showActions<T>(
    BuildContext context, {
    required ReaderSettingsController settings,
    required String title,
    required List<List<AppSheetAction<T>>> groups,
  }) async {
    Future<Object?>? gone;
    final picked = await show<T>(
      context,
      settings: settings,
      barrierColor: Colors.transparent,
      builder: (context) {
        gone ??= ModalRoute.of(context)?.completed;
        return ReaderSheetScaffold(
          title: title,
          // 只有十來列固定的操作，第一格就畫得完；和其他列操作的面板一樣，
          // 一打開就有字。
          skeletonEntrance: false,
          children: [
            for (final actions in groups)
              AppSheetAction.section(context, actions),
          ],
        );
      },
    );
    if (picked != null) await gone;
    return picked;
  }
}

/// 閱讀器設定面板的版面：和 App 其他底部面板同一個（[AppBottomSheet]），
/// 內容重的滑入時先畫骨架；配色取自 [ReaderMenuSheet] 套上的選單主題。
///
/// 畫骨架的面板還在畫面外的那一格只建頁首、先量前面幾列的字，剩下的露出來
/// 才量（[SheetMeasuring]）：全擠在點下去的那一格，會慢一拍才滑出來
/// （ADR 0037 策略一）。
class ReaderSheetScaffold extends StatefulWidget {
  const ReaderSheetScaffold({
    super.key,
    required this.title,
    required this.children,
    this.maxHeightFactor = 0.9,
    this.skeletonEntrance = true,
  });

  final String title;
  final List<Widget> children;

  /// 面板最大高度佔螢幕高度的比例；需要同時看到正文的面板使用較小值。
  final double maxHeightFactor;

  /// 見 [AppBottomSheet.skeletonEntrance]。
  final bool skeletonEntrance;

  @override
  State<ReaderSheetScaffold> createState() => _ReaderSheetScaffoldState();
}

class _ReaderSheetScaffoldState extends State<ReaderSheetScaffold>
    with SingleTickerProviderStateMixin, HiddenFirstFrame {
  /// 骨架要的字都量過了；不是剛打開時掛上的不必先量。
  late bool _measured = !firstFrameHidden;

  /// 量字的骨架換成內容的骨架時接著同一口氣：各自計時的話，新的從最深起，
  /// 量得越久跳得越多。
  late final SharedSkeletonBreath _breath = SharedSkeletonBreath.immediate(
    vsync: this,
  );

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SharedSkeletonBreathScope(
    breath: _breath,
    child: AppBottomSheet(
      title: widget.title,
      maxHeightFactor: widget.maxHeightFactor,
      skeletonEntrance: widget.skeletonEntrance,
      scrollableContent: widget.skeletonEntrance && !_measured
          ? SheetMeasuring(
              hidden: firstFrameHidden,
              onMeasured: () => setState(() => _measured = true),
              children: widget.children,
            )
          : null,
      children: widget.children,
    ),
  );
}
