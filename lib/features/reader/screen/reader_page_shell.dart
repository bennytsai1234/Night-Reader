import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show TextDirection;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:night_reader/features/reader/features/menu/reader_failure_layer.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/layout/reader_layout_constants.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_layout.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/progress/reader_chapter_shares.dart';
import 'package:night_reader/features/reader/layout/reader_typography.dart';
import 'package:night_reader/features/reader/screen/reader_battery_glyph.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_device_channel.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';

/// 閱讀頁面框架的垂直幾何：頁首、正文、頁尾各佔的高度。
///
/// 頁首佔用狀態列（或隱藏狀態列後剩下的鏡頭挖孔區）；有資訊時，
/// 狀態列顯示中會在其下方多一條資訊列，隱藏時則直接把資訊放進該區。
/// 上邊距是正文與頁首之間的距離；下邊距是正文與頁尾資訊列（沒有頁尾時
/// 為畫面底部的系統內距）之間的距離。
///
/// 隱藏狀態列時，頁首只依 topCutoutExtent（鏡頭挖孔與曲面邊緣佔掉的
/// 高度）決定，不看狀態列當下的內距：從後台回到前台時系統會先把狀態列
/// 叫回來、再由 App 收起，這段期間的內距變動不得推動正文。
@immutable
final class ReaderPageChromeLayout {
  const ReaderPageChromeLayout._({
    required this.headerExtent,
    required this.headerRowTop,
    required this.footerExtent,
    required this.footerRowBottom,
    required this.contentTop,
    required this.contentBottom,
    required this.showHeaderInfo,
    required this.showFooterInfo,
  });

  /// [topCutoutExtent] 為 null 表示尚未取得挖孔高度，暫以系統內距代替。
  /// [footerOffset] 為頁尾資訊列底部到畫面底部的距離。
  factory ReaderPageChromeLayout.resolve({
    required EdgeInsets mediaPadding,
    double? topCutoutExtent,
    required bool hideStatusBar,
    required bool showHeaderInfo,
    required bool showFooterInfo,
    required double paddingTop,
    required double paddingBottom,
    required double footerOffset,
    double infoFontSize = kReaderInfoFontSize,
  }) {
    final infoRow = readerInfoRowHeightFor(infoFontSize);
    final top = hideStatusBar
        ? topCutoutExtent ?? mediaPadding.top
        : mediaPadding.top;
    final double headerExtent;
    final double headerRowTop;
    if (!showHeaderInfo) {
      headerExtent = top;
      headerRowTop = top;
    } else if (hideStatusBar) {
      headerExtent = top > infoRow ? top : infoRow;
      headerRowTop = 0;
    } else {
      headerExtent = top + infoRow;
      headerRowTop = top;
    }
    final footerRowBottom = footerOffset;
    final footerExtent = showFooterInfo
        ? footerRowBottom + readerFooterRowHeightFor(infoFontSize)
        : mediaPadding.bottom;
    return ReaderPageChromeLayout._(
      headerExtent: headerExtent,
      headerRowTop: headerRowTop,
      footerExtent: footerExtent,
      footerRowBottom: footerRowBottom,
      contentTop: headerExtent + paddingTop,
      contentBottom: footerExtent + paddingBottom,
      showHeaderInfo: showHeaderInfo,
      showFooterInfo: showFooterInfo,
    );
  }

  final double headerExtent;

  /// 頁首資訊列在頁首區內的起點；狀態列顯示時位於狀態列下方。
  final double headerRowTop;
  final double footerExtent;

  /// 頁尾資訊列底部到畫面底部的距離。
  final double footerRowBottom;
  final double contentTop;
  final double contentBottom;
  final bool showHeaderInfo;
  final bool showFooterInfo;
}

/// 頁首頁尾資訊列的狀態與樣子。只有真的變了才通知，資訊列自己聽它重建。
@immutable
final class ReaderInfoSnapshot {
  const ReaderInfoSnapshot({
    required this.state,
    this.target,
    this.autoPaging = false,
    this.fontFamily,
    this.clockFormat = ReaderClockFormat.phone,
    this.progressFractionDigits = 1,
  });

  /// 骨架、資訊或收起。
  final ReaderInfoState state;

  /// [state] 還沒變成 [ReaderInfoState.ready] 時，骨架描述的位置。
  final ReaderInfoTarget? target;

  /// 自動翻頁中：頁首或頁尾多一個圖示。
  final bool autoPaging;

  /// 頁首頁尾和正文用同一套字型（ADR 0045）；null 是系統字型。
  final String? fontFamily;

  /// 頁首頁尾時間的寫法；全書進度顯示到小數第幾位。
  final ReaderClockFormat clockFormat;
  final int progressFractionDigits;

  @override
  bool operator ==(Object other) {
    if (other is! ReaderInfoSnapshot ||
        other.state != state ||
        other.autoPaging != autoPaging ||
        other.fontFamily != fontFamily ||
        other.clockFormat != clockFormat ||
        other.progressFractionDigits != progressFractionDigits) {
      return false;
    }
    final a = target;
    final b = other.target;
    if (identical(a, b)) return true;
    return a != null &&
        b != null &&
        a.chapterIndex == b.chapterIndex &&
        a.chapterCount == b.chapterCount &&
        a.title == b.title &&
        identical(a.shares, b.shares);
  }

  @override
  int get hashCode => Object.hash(
    state,
    autoPaging,
    fontFamily,
    clockFormat,
    progressFractionDigits,
    target?.chapterIndex,
    target?.chapterCount,
    target?.title,
  );
}

/// 下方選單要的朗讀與自動翻頁狀態；只有真的變了才通知。
@immutable
final class ReaderMenuStatus {
  const ReaderMenuStatus({
    this.isAutoPaging = false,
    this.ttsPhase = ReaderTtsPhase.idle,
    this.sleepTimer,
    this.ttsPlaying = false,
  });

  final bool isAutoPaging;
  final ReaderTtsPhase ttsPhase;
  final SleepTimer? sleepTimer;
  final bool ttsPlaying;

  @override
  bool operator ==(Object other) =>
      other is ReaderMenuStatus &&
      other.isAutoPaging == isAutoPaging &&
      other.ttsPhase == ttsPhase &&
      identical(other.sleepTimer, sleepTimer) &&
      other.ttsPlaying == ttsPlaying;

  @override
  int get hashCode =>
      Object.hash(isAutoPaging, ttsPhase, sleepTimer, ttsPlaying);
}

class ReaderPageShell extends StatelessWidget {
  const ReaderPageShell({
    super.key,
    required this.book,
    required this.content,
    required this.chapterPanel,
    required this.chapterPanelController,
    required this.backgroundColor,
    required this.infoColor,
    required this.textColor,
    required this.controlsVisible,
    required this.menusReady,
    required this.info,
    required this.originName,
    this.onOpenOrigin,
    this.progressListenable,
    required this.navigation,
    required this.menuStatus,
    required this.hideStatusBar,
    required this.headerInfo,
    required this.footerInfo,
    required this.paddingHorizontal,
    required this.menuInset,
    required this.paddingTop,
    required this.paddingBottom,
    required this.footerOffset,
    this.infoFontSize = kReaderInfoFontSize,
    required this.edgeFade,
    this.topCutoutExtent,
    required this.dayNightIcon,
    required this.dayNightTooltip,
    required this.lifecycle,
    required this.failure,
    required this.onExitIntent,
    required this.onSystemBack,
    required this.onAddBookmark,
    required this.onOpenDrawer,
    required this.onTts,
    required this.onTimedTts,
    required this.onStopTts,
    required this.onInterface,
    required this.onAdvanced,
    required this.onAutoPage,
    required this.onToggleDayNight,
    required this.onReplaceRule,
    this.onAutoPageSettings,
    this.onReplaceRuleSettings,
    this.onDayNightSettings,
    required this.onShowControls,
    required this.onDismissControls,
    required this.onPrevChapter,
    required this.onNextChapter,
    required this.onScrubStart,
    required this.onScrubbing,
    required this.onScrubEnd,
    this.brightnessControl,
    this.onMenuHidden,
    this.onChapterPanelChanged,
    this.onChapterPanelClosed,
  });

  final Book book;
  final Widget content;

  /// 左側的目錄面板與開關它的遙控器（[ReaderSidePanel]）。
  final ReaderChaptersDrawer chapterPanel;
  final ReaderSidePanelController chapterPanelController;
  final Color backgroundColor;

  /// 頁首／頁尾資訊列的文字與圖示色。
  final Color infoColor;

  /// 正文色：資訊列的載入骨架與正文骨架同色。
  final Color textColor;

  /// 閱讀選單開著。只有選單的滑動、收起手勢與頁首頁尾的點擊層聽它，選單
  /// 開關時這個框架與選單內容都不重建（ADR 0029 做法 3）。
  final ValueListenable<bool> controlsVisible;

  /// 上下選單與亮度條可以建了：開書的第一幀只建頁首頁尾、紙與骨架，選單等
  /// 正文掀開、畫面停下才建（ADR 0037 策略一）。這之前叫出選單時當下就
  /// 建，建好的下一幀才開始滑入。
  final ValueListenable<bool> menusReady;

  /// 頁首頁尾資訊列的狀態與樣子；只有它變了，資訊列才重建。
  final ValueListenable<ReaderInfoSnapshot> info;
  final String originName;

  /// 點書源膠囊（見 [ReaderTopMenu.onOpenOrigin]）。
  final VoidCallback? onOpenOrigin;
  final ValueListenable<ProgressSnapshot?>? progressListenable;

  /// 章數、目前章（小訊號）與章名；上方選單的章名、上一章／下一章與頁首
  /// 頁尾的章名都照它，捲動途中換章時只有這幾處更新。
  final ReaderChapterNavigationState navigation;

  /// 下方選單的自動翻頁、朗讀與定時；只有它變了，下方選單才重建。
  final ValueListenable<ReaderMenuStatus> menuStatus;
  final bool hideStatusBar;
  final ReaderInfoSlots headerInfo;
  final ReaderInfoSlots footerInfo;

  /// 正文的左右邊距；頁首頁尾資訊列的左右內距也用它。
  final double paddingHorizontal;

  /// 上下選單離畫面左右邊多遠（`ReaderSettingsController.menuInsetFor`）；
  /// 亮度條和它對齊，但最多離左邊 16。只有它變了，選單與亮度條才重建。
  final ValueListenable<double> menuInset;
  final double paddingTop;
  final double paddingBottom;

  /// 頁尾資訊列底部到畫面底部的距離。
  final double footerOffset;

  /// 頁首頁尾資訊的字級；那一列的高度與圖示跟著它。
  final double infoFontSize;

  /// 正文上下緣漸隱的最大高度；0 是不漸隱。
  final double edgeFade;

  /// 鏡頭挖孔與曲面邊緣佔掉的上緣高度；null 表示尚未取得。
  final double? topCutoutExtent;
  final IconData dayNightIcon;
  final String dayNightTooltip;

  /// 是 [ReaderLifecycle.unavailable] 時蓋上失敗畫面：中間是 [failure]
  /// （原因與動作），左上角是返回。
  final ValueListenable<ReaderLifecycle?> lifecycle;
  final WidgetBuilder failure;

  /// 頂部返回鈕與失敗畫面的返回：直接走離開流程。
  final VoidCallback onExitIntent;

  /// 系統返回且目錄沒開著時呼叫：由頁面決定先收起什麼。
  final VoidCallback onSystemBack;
  final VoidCallback? onAddBookmark;
  final VoidCallback onOpenDrawer;

  final VoidCallback onTts;
  final VoidCallback onTimedTts;
  final VoidCallback onStopTts;
  final VoidCallback onInterface;
  final VoidCallback onAdvanced;
  final VoidCallback onAutoPage;
  final VoidCallback onToggleDayNight;
  final VoidCallback onReplaceRule;

  /// 圓鈕長按（見 [ReaderBottomMenu.onAutoPageSettings]）。
  final VoidCallback? onAutoPageSettings;
  final VoidCallback? onReplaceRuleSettings;
  final VoidCallback? onDayNightSettings;
  final VoidCallback onShowControls;
  final VoidCallback onDismissControls;
  final VoidCallback onPrevChapter;
  final VoidCallback onNextChapter;
  final ValueChanged<double> onScrubStart;
  final ValueChanged<double> onScrubbing;
  final ValueChanged<double> onScrubEnd;
  final Widget? brightnessControl;

  /// 上下選單與亮度條收完、完全移出畫面時呼叫。三塊同時出發、收起時長
  /// 相同，跟著下方選單的收起動畫。
  final VoidCallback? onMenuHidden;

  /// 目錄開始打開（true）與開始收起（false）時呼叫。
  final ValueChanged<bool>? onChapterPanelChanged;

  /// 目錄收到底、離開畫面時呼叫。
  final VoidCallback? onChapterPanelClosed;

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final layout = ReaderPageChromeLayout.resolve(
      mediaPadding: mediaPadding,
      topCutoutExtent: topCutoutExtent,
      hideStatusBar: hideStatusBar,
      showHeaderInfo: !headerInfo.isEmpty,
      showFooterInfo: !footerInfo.isEmpty,
      paddingTop: paddingTop,
      paddingBottom: paddingBottom,
      footerOffset: footerOffset,
      infoFontSize: infoFontSize,
    );
    // 正文與頁首、頁尾之間的空隙（上下邊距）裡的漸隱，最多 [edgeFade]。
    // 邊距是 0 時沒有空隙，切口照舊。
    final fadeTop = math.min(layout.contentTop - layout.headerExtent, edgeFade);
    final fadeBottom = math.min(
      layout.contentBottom - layout.footerExtent,
      edgeFade,
    );
    // 自動翻頁提示放在頁尾；頁尾關閉時改放頁首。
    final autoPageInFooter = layout.showFooterInfo;
    final page = PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // 目錄在畫面上（含手指正拉著）時返回只收目錄。
        if (chapterPanelController.isOnScreen) {
          chapterPanelController.close();
          return;
        }
        onSystemBack();
      },
      // 目錄蓋在 Scaffold 的內容上、不蓋 Scaffold 自己：提示（SnackBar）畫在
      // 暗幕與目錄上面，目錄裡左滑刪書籤、標註的「復原」點得到。
      child: Scaffold(
        body: SteadyTextStyle(
          child: ReaderSidePanel(
            controller: chapterPanelController,
            panel: chapterPanel,
            onOpenChanged: onChapterPanelChanged,
            onClosed: onChapterPanelClosed,
            child: Container(
              color: backgroundColor,
              child: Stack(
                children: [
                  // 正文上下緣常露出半行（ADR 0006）。正文區本身不動：跨在邊上
                  // 的那一行畫進正文與頁首頁尾之間的空隙，在空隙裡漸隱，不蓋到
                  // 頁首頁尾，也不淡掉正文區裡的字。
                  Positioned.fill(
                    top: layout.contentTop - fadeTop,
                    bottom: layout.contentBottom - fadeBottom,
                    child: ClipRect(
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: fadeTop,
                          bottom: fadeBottom,
                        ),
                        child: content,
                      ),
                    ),
                  ),
                  if (fadeTop > 0)
                    Positioned(
                      top: layout.contentTop - fadeTop,
                      left: 0,
                      right: 0,
                      child: EdgeFade(
                        edge: AxisDirection.up,
                        height: fadeTop,
                        color: backgroundColor,
                      ),
                    ),
                  if (fadeBottom > 0)
                    Positioned(
                      bottom: layout.contentBottom - fadeBottom,
                      left: 0,
                      right: 0,
                      child: EdgeFade(
                        edge: AxisDirection.down,
                        height: fadeBottom,
                        color: backgroundColor,
                      ),
                    ),
                  if (layout.headerExtent > 0)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: layout.headerExtent,
                      child: _ShowControlsTap(
                        controlsVisible: controlsVisible,
                        onShowControls: onShowControls,
                        child: ColoredBox(
                          color: backgroundColor,
                          child: layout.showHeaderInfo
                              ? Padding(
                                  padding: EdgeInsets.only(
                                    top: layout.headerRowTop,
                                  ),
                                  child: Center(
                                    child:
                                        ValueListenableBuilder<
                                          ReaderInfoSnapshot
                                        >(
                                          valueListenable: info,
                                          builder: (context, snapshot, _) =>
                                              _InfoLayer(
                                                state: snapshot.state,
                                                builder: (skeleton) => _InfoRow(
                                                  shell: this,
                                                  info: snapshot,
                                                  slots: headerInfo,
                                                  showAutoPage:
                                                      snapshot.autoPaging &&
                                                      !autoPageInFooter,
                                                  skeleton: skeleton,
                                                ),
                                              ),
                                        ),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    ),
                  if (layout.showFooterInfo)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      height: layout.footerExtent,
                      child: _ShowControlsTap(
                        controlsVisible: controlsVisible,
                        onShowControls: onShowControls,
                        child: _PermanentInfoBar(
                          shell: this,
                          info: info,
                          rowBottom: layout.footerRowBottom,
                        ),
                      ),
                    ),
                  Positioned.fill(child: _buildFailure(layout)),
                  Positioned.fill(
                    child: _ReaderControlsDismissLayer(
                      controlsVisible: controlsVisible,
                      onDismiss: onDismissControls,
                    ),
                  ),
                  Positioned.fill(
                    // 選單和頁面之間隔一層不取焦點、不進鍵盤巡覽的 Focus：目錄
                    // 面板的焦點範圍開關時，選單裡的 Focus 不跟著重建（同
                    // `app_page_transition.dart`，ADR 0037 策略二）。
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      includeSemantics: false,
                      child: _DeferredMenus(
                        ready: menusReady,
                        controlsVisible: controlsVisible,
                        builder: (controlsVisible) =>
                            _buildMenus(controlsVisible, layout),
                        onHidden: onMenuHidden,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // 提示浮在紙上，淺色照閱讀選單的顏色；目錄或選單開著時比它們暗一階。
    return ReaderNoticeSurface(
      menus: [chapterPanelController.shown, controlsVisible],
      child: page,
    );
  }

  /// 開書取不到正文：整層只淡入、不移動，不然紙掀開的那一幀會突然多出
  /// 一整組。空白處點一下叫出選單，同頁首頁尾。
  Widget _buildFailure(ReaderPageChromeLayout layout) =>
      ValueListenableBuilder<ReaderLifecycle?>(
        valueListenable: lifecycle,
        builder: (context, lifecycle, _) => AnimatedSwitcher(
          duration: AppMotion.fade,
          switchInCurve: AppMotion.fadeCurve,
          switchOutCurve: AppMotion.fadeCurve,
          child: lifecycle == ReaderLifecycle.unavailable
              ? _ShowControlsTap(
                  key: const ValueKey('reader-remedy'),
                  controlsVisible: controlsVisible,
                  onShowControls: onShowControls,
                  child: ValueListenableBuilder<double>(
                    valueListenable: menuInset,
                    builder: (context, inset, child) => ReaderFailureLayer(
                      onBack: onExitIntent,
                      menuShown: controlsVisible,
                      horizontalInset: inset,
                      topInset: _menuTopInset(context, layout),
                      child: child!,
                    ),
                    child: Builder(builder: failure),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      );

  /// 上方選單離螢幕頂端多遠；null 照 [ReaderTopMenu] 自己的。頁首有資訊列
  /// 時緊貼它，重疊一個實體像素，避免交界露出正文筆畫。
  double? _menuTopInset(BuildContext context, ReaderPageChromeLayout layout) =>
      hideStatusBar && layout.showHeaderInfo
      ? layout.headerExtent - 1 / MediaQuery.devicePixelRatioOf(context)
      : null;

  /// 上下選單與亮度條；[controlsVisible] 是它們自己聽的開關
  /// （[_DeferredMenus]）。
  Widget _buildMenus(
    ValueListenable<bool> controlsVisible,
    ReaderPageChromeLayout layout,
  ) {
    return ValueListenableBuilder<double>(
      valueListenable: menuInset,
      builder: (context, inset, _) {
        // 亮度條和上下選單的左緣對齊，但最多離邊 16：正文欄
        // 收窄、選單收到畫面中間時，亮度條留在畫面左邊，不壓
        // 到正文。
        final brightnessSide = math.min(inset, AppGrouped.margin);
        return ReaderMenuLayout(
          controlsVisible: controlsVisible,
          brightnessSide: brightnessSide,
          top: ReaderTopMenu(
            horizontalInset: inset,
            topInset: _menuTopInset(context, layout),
            controlsVisible: controlsVisible,
            bookName: context.zh(book.name),
            navigation: navigation,
            originName: originName,
            onOpenOrigin: onOpenOrigin,
            onBack: onExitIntent,
            actionIcon: Icons.bookmark_add_outlined,
            actionLabel: '加入書籤',
            onAction: onAddBookmark,
          ),
          bottom: ValueListenableBuilder<ReaderMenuStatus>(
            valueListenable: menuStatus,
            builder: (context, status, _) => ReaderBottomMenu(
              horizontalInset: inset,
              controlsVisible: controlsVisible,
              navigation: navigation,
              isAutoPaging: status.isAutoPaging,
              dayNightIcon: dayNightIcon,
              dayNightTooltip: dayNightTooltip,
              onOpenDrawer: onOpenDrawer,
              onTts: onTts,
              onTimedTts: onTimedTts,
              onInterface: onInterface,
              onAdvanced: onAdvanced,
              onAutoPage: onAutoPage,
              onToggleDayNight: onToggleDayNight,
              onReplaceRule: onReplaceRule,
              onAutoPageSettings: onAutoPageSettings,
              onReplaceRuleSettings: onReplaceRuleSettings,
              onStopTts: onStopTts,
              onDayNightSettings: onDayNightSettings,
              onPrevChapter: onPrevChapter,
              onNextChapter: onNextChapter,
              onScrubStart: onScrubStart,
              onScrubbing: onScrubbing,
              onScrubEnd: onScrubEnd,
              progressListenable: progressListenable,
              sleepTimer: status.sleepTimer,
              ttsPhase: status.ttsPhase,
              onHidden: onMenuHidden,
            ),
          ),
          brightness: brightnessControl,
        );
      },
    );
  }
}

/// 上下選單與亮度條等 [ready] 才建；還沒建好就叫出選單（[controlsVisible]
/// 變成開著）時當下建。選單的滑入照建好時的開關起步，所以交給選單的開關
/// （[builder] 的參數）在當下建的那一幀還是收著，下一幀才打開，照常滑入。
class _DeferredMenus extends StatefulWidget {
  const _DeferredMenus({
    required this.ready,
    required this.controlsVisible,
    required this.builder,
    this.onHidden,
  });

  final ValueListenable<bool> ready;
  final ValueListenable<bool> controlsVisible;
  final Widget Function(ValueListenable<bool> controlsVisible) builder;

  /// 當下建的選單在打開前又收起：選單沒滑進來，不會有收起動畫播完的那一下，
  /// 這裡代為通知（[ReaderPageShell.onMenuHidden]）。
  final VoidCallback? onHidden;

  @override
  State<_DeferredMenus> createState() => _DeferredMenusState();
}

class _DeferredMenusState extends State<_DeferredMenus> {
  /// 選單自己聽的開關：建好後跟著 [_DeferredMenus.controlsVisible]。
  late final ValueNotifier<bool> _visible = ValueNotifier(false);

  bool _built = false;

  /// 當下建的選單還等著下一幀才打開。
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    widget.ready.addListener(_onChanged);
    widget.controlsVisible.addListener(_onChanged);
    _sync();
  }

  @override
  void didUpdateWidget(_DeferredMenus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ready != widget.ready) {
      oldWidget.ready.removeListener(_onChanged);
      widget.ready.addListener(_onChanged);
    }
    if (oldWidget.controlsVisible != widget.controlsVisible) {
      oldWidget.controlsVisible.removeListener(_onChanged);
      widget.controlsVisible.addListener(_onChanged);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.ready.removeListener(_onChanged);
    widget.controlsVisible.removeListener(_onChanged);
    _visible.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_sync()) setState(() {});
  }

  /// 照兩個開關更新；回傳這一次是不是剛決定要建（要重建）。
  bool _sync() {
    final visible = widget.controlsVisible.value;
    if (!_built) {
      final ready = widget.ready.value;
      if (!ready && !visible) return false;
      _built = true;
      if (ready) {
        _visible.value = visible;
      } else {
        _openNextFrame();
      }
      return true;
    }
    if (!_opening) _visible.value = visible;
    return false;
  }

  /// 選單在這一幀收著建好，下一幀才照開關打開、開始滑入。
  void _openNextFrame() {
    _opening = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _opening = false;
        if (!mounted) return;
        final visible = widget.controlsVisible.value;
        _visible.value = visible;
        if (!visible) widget.onHidden?.call();
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    if (!_built) return const SizedBox.shrink();
    return widget.builder(_visible);
  }
}

/// 頁首頁尾資訊列目前要畫什麼。
enum ReaderInfoState {
  /// 不畫：開書取不到正文（正文區改顯示錯誤）。已經畫出的骨架整條淡掉。
  hidden,

  /// 正文還沒排好（開書、跳到別章、改排版或重載內容）：每個欄位畫成骨架。
  loading,

  /// 正文已排好：顯示真正的資訊。
  ready,
}

/// 載入期間頁首頁尾描述的位置：要開、要跳去的那一章。骨架照這一章的章名與
/// 進度排字量寬度，換成資訊時字一樣長。正文排好前畫面上那一章（[ReaderChapterNavigationState.current]）
/// 還不是要開的那一章，進度也還沒算出來；照它們量，骨架會缺一條、照舊章或
/// 照「…」量得太短。
@immutable
final class ReaderInfoTarget {
  const ReaderInfoTarget({
    required this.chapterIndex,
    required this.chapterCount,
    required this.title,
    this.shares,
  });

  final int chapterIndex;
  final int chapterCount;
  final String title;

  /// 每章佔全書多少，跳到章首時的全書進度照它算，和排好後一樣。
  final ReaderChapterShares? shares;

  /// 這一章的進度：進度通道已經是這一章（例如開書時先放進去的上次進度）就
  /// 用它，否則當作在章首。跳章跳到章首，數字和排好後一樣；開書沒有上次
  /// 進度時章內百分比不知道，位數通常一樣。
  ///
  /// 同一章時只沿用它的章內比例；章數與每章佔全書多少用這次的（[shares]，
  /// 開書時排正文前就讀好），這次還沒讀到時才用它記下的（上次存的骨架頁）。
  ProgressSnapshot progressFrom(ProgressSnapshot? progress) {
    final sameChapter =
        progress != null && progress.chapterIndex == chapterIndex;
    final current = shares?.chapterCount == chapterCount ? shares : null;
    final keepRecorded =
        current == null && sameChapter && progress.chapterCount == chapterCount;
    return ProgressSnapshot(
      chapterIndex: chapterIndex,
      chapterCount: chapterCount,
      chapterPercent: sameChapter ? progress.chapterPercent : 0,
      chapterStart: keepRecorded
          ? progress.chapterStart
          : current?.startOf(chapterIndex),
      chapterShare: keepRecorded
          ? progress.chapterShare
          : current?.shareOf(chapterIndex),
    );
  }
}

/// 資訊列在骨架與真正資訊之間交叉淡換：骨架照資訊的寬度畫在同一個位置，
/// 看起來是文字變成長條、長條再變回文字。變成骨架、以及骨架換成資訊（和
/// 正文一起）都照骨架換場（[SkeletonReveal]）的方式與時長，收起（取不到
/// 正文）用 [AppMotion.fade]。開書進場時骨架一開始就停在最深，隨頁面滑入
/// ，不另外播長出動畫。系統關閉動畫時直接到位。
class _InfoLayer extends StatefulWidget {
  const _InfoLayer({required this.state, required this.builder});

  final ReaderInfoState state;

  /// 畫出資訊列；`skeleton` 為 true 時每個欄位畫成骨架。
  final Widget Function(bool skeleton) builder;

  @override
  State<_InfoLayer> createState() => _InfoLayerState();
}

class _InfoLayerState extends State<_InfoLayer> with TickerProviderStateMixin {
  late final AnimationController _skeleton = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
    value: widget.state == ReaderInfoState.loading ? 1 : 0,
  )..addStatusListener(_onFadeStatus);
  late final AnimationController _info = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
    value: widget.state == ReaderInfoState.ready ? 1 : 0,
  )..addStatusListener(_onFadeStatus);

  bool _reduceMotion = false;

  /// 這一次換進來的是骨架還是資訊。
  SkeletonRevealSide _incoming = SkeletonRevealSide.content;

  /// 這一次換場是不是由左而右；收起一律整條淡。
  bool _sweep = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion == reduceMotion) return;
    _reduceMotion = reduceMotion;
    if (reduceMotion) {
      _skeleton.value = widget.state == ReaderInfoState.loading ? 1 : 0;
      _info.value = widget.state == ReaderInfoState.ready ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(_InfoLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) _sync(from: oldWidget.state);
  }

  @override
  void dispose() {
    _skeleton.dispose();
    _info.dispose();
    super.dispose();
  }

  void _sync({ReaderInfoState? from}) {
    // 骨架與資訊在同一個位置交叉淡換，兩者都從目前的濃淡接著走，切換途中
    // 再切回來不會先閃空。
    final state = widget.state;
    final toSkeleton = state == ReaderInfoState.loading;
    final toInfo =
        from == ReaderInfoState.loading && state == ReaderInfoState.ready;
    final reveal = toSkeleton || toInfo ? SkeletonReveal.of(context) : null;
    // 換場途中反過來時沿用這一輪的方向與方式倒著走：換掉 _incoming 會讓
    // 左右的濃淡在同一幀對調。
    if (!_skeleton.isAnimating && !_info.isAnimating) {
      _incoming = toSkeleton
          ? SkeletonRevealSide.skeleton
          : SkeletonRevealSide.content;
      _sweep = reveal?.sweeps ?? false;
    }
    final duration = reveal?.duration ?? AppMotion.fade;
    _info.duration = duration;
    _skeleton.duration = duration;
    _animate(_skeleton, toSkeleton ? 1 : 0);
    _animate(_info, state == ReaderInfoState.ready ? 1 : 0);
  }

  void _animate(AnimationController controller, double target) {
    if (_reduceMotion) {
      controller.value = target;
    } else {
      // 濃淡停在目標上不代表動畫停了：剛開始往反方向走的動畫還沒動，
      // 也要轉回來；已經在終點時 forward／reverse 不會動。
      unawaited(target == 1 ? controller.forward() : controller.reverse());
    }
  }

  void _onFadeStatus(AnimationStatus status) {
    // 淡出完的一層移出畫面（骨架的呼吸動畫跟著停）。
    if (status == AnimationStatus.dismissed && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final showInfo = state == ReaderInfoState.ready || !_info.isDismissed;
    final showSkeleton =
        state == ReaderInfoState.loading || !_skeleton.isDismissed;
    // 兩層各帶 key：一層淡完移出時另一層的位置往前挪，沒有 key 會被接到
    // 移走那一層的元素上重建，骨架的呼吸從頭開始、資訊的時鐘電量重訂閱。
    return Stack(
      alignment: Alignment.center,
      children: [
        if (showInfo)
          SkeletonRevealLayer(
            key: const ValueKey(SkeletonRevealSide.content),
            presence: _info,
            side: SkeletonRevealSide.content,
            incoming: _incoming,
            sweep: _sweep,
            child: widget.builder(false),
          ),
        if (showSkeleton)
          SkeletonRevealLayer(
            key: const ValueKey(SkeletonRevealSide.skeleton),
            presence: _skeleton,
            side: SkeletonRevealSide.skeleton,
            incoming: _incoming,
            sweep: _sweep,
            child: Skeleton(child: widget.builder(true)),
          ),
      ],
    );
  }
}

class _PermanentInfoBar extends StatelessWidget {
  const _PermanentInfoBar({
    required this.shell,
    required this.info,
    required this.rowBottom,
  });

  final ReaderPageShell shell;
  final ValueListenable<ReaderInfoSnapshot> info;

  /// 資訊列底部到畫面底部的距離。
  final double rowBottom;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            shell.backgroundColor.withValues(alpha: 0.0),
            shell.backgroundColor.withValues(alpha: 0.88),
          ],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: rowBottom),
        child: Align(
          alignment: Alignment.topCenter,
          child: ValueListenableBuilder<ReaderInfoSnapshot>(
            valueListenable: info,
            builder: (context, snapshot, _) => _InfoLayer(
              state: snapshot.state,
              builder: (skeleton) => _InfoRow(
                shell: shell,
                info: snapshot,
                slots: shell.footerInfo,
                showAutoPage: snapshot.autoPaging,
                rowHeight: readerFooterRowHeightFor(shell.infoFontSize),
                skeleton: skeleton,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一條資訊列：左欄可省略、右欄靠右；兩欄都放不下時各自以刪節號收尾。
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.shell,
    required this.info,
    required this.slots,
    required this.showAutoPage,
    this.rowHeight,
    this.skeleton = false,
  });

  final ReaderPageShell shell;

  /// 資訊列的狀態與樣子（章名、進度、字型、時間格式）。
  final ReaderInfoSnapshot info;
  final ReaderInfoSlots slots;
  final bool showAutoPage;

  /// null 時是頁首那一列的高度。
  final double? rowHeight;

  /// 每個欄位畫成骨架（見 [_InfoItemSkeleton]），不提供語意。
  final bool skeleton;

  @override
  Widget build(BuildContext context) {
    // 章內進度與目前章各自是小訊號，資訊列自己聽，捲動途中不重建閱讀頁。
    final progressListenable = shell.progressListenable;
    // 和正文一樣不跟手機的字型大小放大，字級只照閱讀器自己的「頁首頁尾字級」：
    // 那一列的高度照這個字級算，跟著手機放大就放不下，會被螢幕底邊切掉
    //
    return MediaQuery.withNoTextScaling(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          progressListenable,
          shell.navigation.currentTitleChanges,
        ]),
        builder: (context, _) => _buildRow(context, progressListenable?.value),
      ),
    );
  }

  Widget _buildRow(BuildContext context, ProgressSnapshot? live) {
    // 載入中的骨架照要開的那一章排字（[ReaderInfoTarget]）；排好後骨架淡
    // 出途中照真正的資訊，和底下淡入的字一樣。取不到正文時骨架照原樣淡掉。
    final target = skeleton && info.state != ReaderInfoState.ready
        ? info.target
        : null;
    final progress = target?.progressFrom(live) ?? live;
    final title = target?.title;
    final infoColor = shell.infoColor;
    final skeletonColor = skeleton
        ? Skeleton.tint(
            shell.textColor,
            dark:
                ThemeData.estimateBrightnessForColor(shell.backgroundColor) ==
                Brightness.dark,
            strength: SkeletonLook.of(context).strength,
          )
        : null;
    // 字的欄位（書名、章名、進度）照字畫，左右落在筆畫上（[SkeletonText]）；
    // 時鐘、電量與圖示照它們自己的大小畫一條。
    Widget? masked(Widget? child) => switch ((skeletonColor, child)) {
      (null, _) || (_, null) => child,
      (final color?, Text(:final data?)) => SkeletonText(data, color: color),
      // 選了下載字型時字分段（[_infoText]）；骨架照系統字型在前量，中文字
      // 在中文字型裡都是一格寬，長度不變。
      (final color?, Text(:final textSpan?)) => SkeletonText(
        textSpan.toPlainText(),
        color: color,
      ),
      // 只有圖示的欄位（自動翻頁、只有電池、數字畫在電池裡）置中在列上，
      // 不跟字的位置。
      (final color?, final Icon child) => _InfoItemSkeleton(
        color: color,
        onGlyphs: false,
        child: child,
      ),
      (final color?, final _ReaderBattery child)
          when !child.drawsDigitsInLine =>
        _InfoItemSkeleton(color: color, onGlyphs: false, child: child),
      (final color?, final child?) => _InfoItemSkeleton(
        color: color,
        child: child,
      ),
    };
    // 骨架仍看原始文字；完成後只讓真正超出的資訊可以手動橫向拖動。
    Widget? reveal(Widget? item) => switch (item) {
      final Text text when !skeleton => DragOverflowText(child: text),
      _ => item,
    };
    final left = reveal(
      masked(_itemWidget(context, slots.left, progress, title, TextAlign.left)),
    );
    final right = reveal(
      masked(
        _itemWidget(context, slots.right, progress, title, TextAlign.right),
      ),
    );
    // 整列讀成一句：每個欄位自己帶讀屏文字，時鐘與電量跟著自己的更新重算，
    // 不必等這一列因為進度或換章重建。骨架不提供語意。
    Widget semantics({required Widget child}) => skeleton
        ? ExcludeSemantics(child: child)
        : MergeSemantics(child: child);
    return semantics(
      child: Padding(
        // 與正文同一個左右邊距：開「左右對齊」時正文兩緣與資訊列貼齊
        // （ADR 0019）。
        padding: EdgeInsets.symmetric(horizontal: shell.paddingHorizontal),
        child: DefaultTextStyle(
          style: AppTextStyles.uiXs.copyWith(
            fontSize: shell.infoFontSize,
            color: infoColor,
            fontWeight: FontWeight.w400,
            fontFamily: AppTextStyles.punctuationFontFamily,
            fontFamilyFallback: readerFontFallback(info.fontFamily),
            locale: kReaderTextLocale,
          ),
          maxLines: 1,
          overflow: TextOverflow.visible,
          // 資訊欄位內容過長時由 DragOverflowText 檢測並供手動拖動。
          textWidthBasis: TextWidthBasis.longestLine,
          child: SizedBox(
            height: rowHeight ?? readerInfoRowHeightFor(shell.infoFontSize),
            child: Row(
              children: [
                if (showAutoPage) ...[
                  ?masked(
                    Icon(
                      Icons.auto_stories_outlined,
                      size: _infoIconSize(shell.infoFontSize),
                      color: infoColor,
                      semanticLabel: context.ui('自動翻頁中'),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                // 左欄通常放較長的書名／章節名，佔剩餘空間，過長時可拖動；
                // 右欄放短的進度或時間，最多佔一半寬度，盡量完整顯示。
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: left ?? const SizedBox.shrink(),
                          ),
                        ),
                        if (left != null && right != null)
                          const SizedBox(width: AppSpacing.md),
                        if (right != null)
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth / 2,
                            ),
                            child: right,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// [title] 是骨架照要開的那一章排字時的章名；null 時照畫面上這一章。
  Widget? _itemWidget(
    BuildContext context,
    ReaderInfoItem item,
    ProgressSnapshot? progress,
    String? title,
    TextAlign align,
  ) {
    if (item == ReaderInfoItem.none) return null;
    if (item == ReaderInfoItem.time) {
      return _ReaderClock(format: info.clockFormat, textAlign: align);
    }
    if (item.isBattery) {
      return _ReaderBattery(
        item: item,
        color: shell.infoColor,
        fontSize: shell.infoFontSize,
      );
    }
    return _infoText(
      _itemText(context, item, progress, title) ?? '',
      align,
      info.fontFamily,
    );
  }

  String? _itemText(
    BuildContext context,
    ReaderInfoItem item,
    ProgressSnapshot? progress,
    String? title,
  ) {
    final navigation = shell.navigation;
    return switch (item) {
      ReaderInfoItem.none ||
      ReaderInfoItem.time ||
      ReaderInfoItem.battery ||
      ReaderInfoItem.batteryIcon ||
      ReaderInfoItem.batteryWithIcon ||
      ReaderInfoItem.batteryInside => null,
      ReaderInfoItem.bookName => context.zh(shell.book.name),
      ReaderInfoItem.chapterTitle => title ?? navigation.currentTitle,
      ReaderInfoItem.chapterIndex =>
        progress?.chapterIndexLabel ??
            (navigation.chapterCount > 0
                ? '${navigation.currentIndex + 1}/${navigation.chapterCount}'
                : '…'),
      ReaderInfoItem.chapterProgress =>
        progress?.chapterProgressLabel ?? '本章 …',
      ReaderInfoItem.bookProgress =>
        progress?.bookPercentLabel(info.progressFractionDigits) ?? '…%',
    };
  }
}

/// 載入中的一個資訊欄位：照真正內容排版但不畫出，在它佔的寬度上畫一條
/// 和字一樣高的圓角條（同 [SkeletonLine]），資訊淡入時位置不動。
class _InfoItemSkeleton extends StatelessWidget {
  const _InfoItemSkeleton({
    required this.color,
    required this.child,
    this.onGlyphs = true,
  });

  final Color color;
  final Widget child;

  /// 欄位裡有和字排在一起的數字（時間、電量）：長條對準字，見
  /// [_digitsOffset]。
  final bool onGlyphs;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final textScaler = MediaQuery.textScalerOf(context);
    final fontSize = textScaler.scale(style.fontSize ?? 14);
    return Stack(
      alignment: Alignment.center,
      children: [
        Visibility.maintain(visible: false, child: child),
        Positioned.fill(
          child: Center(
            child: Transform.translate(
              offset: Offset(
                0,
                onGlyphs
                    ? _digitsOffset(
                        style,
                        textScaler,
                        Directionality.of(context),
                      )
                    : 0,
              ),
              child: SkeletonBox(
                width: double.infinity,
                height: fontSize * Skeleton.barHeightFactor,
                color: color,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 時間、電量的數字畫在行框中線上下多少：行距上下分得不平均、一行混了
  /// 標點字型與退回的系統字型時，字和行框的中線不在同一高度，差多少看這台
  /// 手機的字型。
  /// 長條移到字上，和照字畫的欄位（[SkeletonText]）一樣。
  static double _digitsOffset(
    TextStyle style,
    TextScaler textScaler,
    ui.TextDirection direction,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: '0', style: style),
      textDirection: direction,
      textScaler: textScaler,
    )..layout();
    final boxes = painter.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 1),
    );
    final offset = boxes.isEmpty
        ? 0.0
        : boxes.first.toRect().center.dy - painter.height / 2;
    painter.dispose();
    return offset;
  }
}

/// 頁首／頁尾的電量；只在系統回報電量變化時重建。
class _ReaderBattery extends StatefulWidget {
  const _ReaderBattery({
    required this.item,
    required this.color,
    required this.fontSize,
  });

  /// [ReaderInfoItem.isBattery] 的其中一種。
  final ReaderInfoItem item;

  /// 數字和字排在同一行（只有數字、電池加數字）；只有電池或數字畫在電池
  /// 裡時，整個欄位置中在電池圖示上。
  bool get drawsDigitsInLine =>
      item == ReaderInfoItem.battery || item == ReaderInfoItem.batteryWithIcon;
  final Color color;
  final double fontSize;

  @override
  State<_ReaderBattery> createState() => _ReaderBatteryState();
}

class _ReaderBatteryState extends State<_ReaderBattery> {
  StreamSubscription<ReaderBattery>? _subscription;
  ReaderBattery? _battery = ReaderDeviceChannel.latestBattery;

  @override
  void initState() {
    super.initState();
    _subscription = ReaderDeviceChannel.battery.listen(
      (battery) {
        // 電壓、溫度變了系統也會報，顯示的內容沒變就不重畫。
        if (mounted && battery != _battery) {
          setState(() => _battery = battery);
        }
      },
      // 非 Android 平台沒有原生端；維持佔位顯示，不影響閱讀。
      onError: (Object _) {},
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final battery = _battery;
    final percent = battery?.percent;
    final number = percent == null ? '…' : '$percent';
    // 四種樣子都讀「電量 N%」；還沒拿到電量時不讀。
    return Semantics(
      label: percent == null ? null : context.ui('電量 $percent%'),
      excludeSemantics: true,
      child: _glyph(battery, percent, number),
    );
  }

  Widget _glyph(ReaderBattery? battery, int? percent, String number) {
    return switch (widget.item) {
      ReaderInfoItem.batteryIcon => ReaderBatteryGlyph(
        percent: percent,
        charging: battery?.charging ?? false,
        color: widget.color,
        fontSize: widget.fontSize,
      ),
      ReaderInfoItem.batteryInside => ReaderBatteryGlyph(
        percent: percent,
        charging: battery?.charging ?? false,
        color: widget.color,
        fontSize: widget.fontSize,
        label: number,
      ),
      ReaderInfoItem.batteryWithIcon => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ReaderBatteryGlyph(
            percent: percent,
            charging: battery?.charging ?? false,
            color: widget.color,
            fontSize: widget.fontSize,
          ),
          SizedBox(width: widget.fontSize * 0.25),
          Flexible(child: Text('$number%')),
        ],
      ),
      _ => Text('$number%'),
    };
  }
}

/// 頁首／頁尾的時鐘；只在分鐘變化時重建。
final DateFormat _clock24 = DateFormat('HH:mm');
final DateFormat _clock12 = DateFormat('h:mm');

/// 資訊列的一段字（書名、章名、進度）。選了下載的字型（[fontFamily]）時，
/// 中日文字另用下載字型在前的字族，英數字照舊系統字型在前，同正文
/// （[readerCjkRuns]）。時鐘只有數字，不必分段。
Widget _infoText(String text, TextAlign align, String? fontFamily) {
  if (fontFamily == null) return Text(text, textAlign: align);
  final cjk = TextStyle(fontFamilyFallback: readerCjkFontFallback(fontFamily));
  final spans = <InlineSpan>[];
  var cursor = 0;
  for (final run in readerCjkRuns(text)) {
    if (run.start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, run.start)));
    }
    spans.add(TextSpan(text: text.substring(run.start, run.end), style: cjk));
    cursor = run.end;
  }
  if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
  return Text.rich(TextSpan(children: spans), textAlign: align);
}

class _ReaderClock extends StatefulWidget {
  const _ReaderClock({required this.format, required this.textAlign});

  final ReaderClockFormat format;
  final TextAlign textAlign;

  @override
  State<_ReaderClock> createState() => _ReaderClockState();
}

class _ReaderClockState extends State<_ReaderClock>
    with WidgetsBindingObserver {
  Timer? _timer;
  late DateTime _now = DateTime.now();
  bool _onstage = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onstage = TickerMode.valuesOf(context).enabled;
    _syncClock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  /// 離開 App 去改手機的 12／24 小時制，回來就照新的寫。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _onstage) {
      setState(_syncClock);
    } else {
      _timer?.cancel();
    }
  }

  /// 手機目前是不是 24 小時制，拿不到就當是。直接問平台，不用 [MediaQuery]：
  /// 只有這一項改變時它不更新（flutter/flutter#194637）。
  bool get _phone24Hour =>
      View.maybeOf(context)?.platformDispatcher.alwaysUse24HourFormat ?? true;

  void _syncClock() {
    _timer?.cancel();
    final state = WidgetsBinding.instance.lifecycleState;
    if (!_onstage || (state != null && state != AppLifecycleState.resumed)) {
      return;
    }
    _now = DateTime.now();
    _timer = Timer(untilNextClockMinute(_now), () {
      if (mounted) setState(_syncClock);
    });
  }

  @override
  Widget build(BuildContext context) {
    final use24Hour = widget.format.uses24Hour(phone24Hour: _phone24Hour);
    final time = (use24Hour ? _clock24 : _clock12).format(_now);
    return Semantics(
      label: context.ui('時間 $time'),
      excludeSemantics: true,
      child: DragOverflowText(child: Text(time, textAlign: widget.textAlign)),
    );
  }
}

/// 頁首、頁尾：選單收著時，完成點擊才叫出選單；從這裡起手的滑動與長按
/// 不算。選單開著時由收起層處理。只有這一層聽選單的開關，[child]（資訊
/// 列）不跟著重建。
class _ShowControlsTap extends StatelessWidget {
  const _ShowControlsTap({
    super.key,
    required this.controlsVisible,
    required this.onShowControls,
    required this.child,
  });

  final ValueListenable<bool> controlsVisible;
  final VoidCallback onShowControls;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controlsVisible,
      builder: (context, visible, child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: visible ? null : onShowControls,
        child: child,
      ),
      child: child,
    );
  }
}

/// 選單開著時，在正文、頁首或頁尾上點一下或開始滑動就收起選單。一直
/// 掛著、在按下的那一刻看選單開著沒有，選單開關時不必重建或搬動這一層。
class _ReaderControlsDismissLayer extends StatefulWidget {
  const _ReaderControlsDismissLayer({
    required this.controlsVisible,
    required this.onDismiss,
  });

  final ValueListenable<bool> controlsVisible;
  final VoidCallback onDismiss;

  @override
  State<_ReaderControlsDismissLayer> createState() =>
      _ReaderControlsDismissLayerState();
}

class _ReaderControlsDismissLayerState
    extends State<_ReaderControlsDismissLayer> {
  int? _pointer;
  Offset? _downPosition;
  bool _dismissed = false;

  /// 裝置觸控門檻的平方（照 [TapGestureRecognizer]）：移動超過它就收起選單，
  /// 和正文開始捲動用同一個門檻。
  late double _slopSquared;

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.controlsVisible.value || event.buttons != kPrimaryButton) {
      _resetTracking();
      return;
    }
    if (_pointer != null) {
      _resetTracking();
      return;
    }
    _pointer = event.pointer;
    _downPosition = event.position;
    _dismissed = false;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _dismissed) return;
    final downPosition = _downPosition;
    if (downPosition == null) return;
    if ((event.position - downPosition).distanceSquared > _slopSquared) {
      _dismissed = true;
      widget.onDismiss();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    final downPosition = _downPosition;
    final shouldDismiss =
        !_dismissed &&
        downPosition != null &&
        (event.position - downPosition).distanceSquared <= _slopSquared;
    _resetTracking();
    if (shouldDismiss) widget.onDismiss();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _pointer) _resetTracking();
  }

  void _resetTracking() {
    _pointer = null;
    _downPosition = null;
    _dismissed = false;
  }

  @override
  Widget build(BuildContext context) {
    final slop =
        MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    _slopSquared = slop * slop;
    // 不擋住底下的正文：在正文上滑動會收起選單，同一次手勢也照常捲動。
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: const SizedBox.expand(),
    );
  }
}

/// 頁首頁尾自動翻頁圖示的大小：預設字級 11 時是 13，跟著字級等比放大。
double _infoIconSize(double fontSize) => 13 * fontSize / kReaderInfoFontSize;
