import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/screen/frame_pieces.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';

import 'reader_menu_entrance.dart';
import 'reader_menu_controller.dart';
import 'reader_menu_layout.dart';
import 'reader_menu_style.dart';

import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';

/// 選單與頁首頁尾用到的章節資訊。目前這一章（[current]）是小訊號：捲動
/// 途中換章時，只有章名、上一章／下一章這幾個聽它的小元件更新，閱讀頁
/// 不重建。
class ReaderChapterNavigationState {
  const ReaderChapterNavigationState({
    required this.chapterCount,
    required this.current,
    required this.scrub,
    required this.titleFor,
    this.titles,
  });

  final int chapterCount;

  /// 畫面上這一章（未正規化，讀 [currentIndex]）。
  final ValueListenable<int> current;
  final ValueListenable<ReaderScrubState> scrub;
  final String Function(int index) titleFor;

  /// 顯示用章名可能變了（同一章重載後套了新的標題規則或繁簡轉換）：章號
  /// 沒變，顯示目前章名的地方也要跟著換。
  final Listenable? titles;

  /// 目前章名跟著變的時機：換章或章名變了。
  Listenable get currentTitleChanges {
    final titles = this.titles;
    return titles == null ? current : Listenable.merge([current, titles]);
  }

  int get currentIndex =>
      chapterCount <= 0 ? 0 : current.value.clamp(0, chapterCount - 1).toInt();
  String get currentTitle => titleFor(currentIndex);
  bool get canNavigateToPrev => chapterCount > 1 && currentIndex > 0;
  bool get canNavigateToNext =>
      chapterCount > 1 && currentIndex < chapterCount - 1;
}

/// 閱讀器下方選單：浮在手勢列上方的圓角玻璃膠囊（章節拖動條與主功能），
/// 膠囊上方另有一排圓形玻璃按鈕。
class ReaderBottomMenu extends StatelessWidget {
  const ReaderBottomMenu({
    super.key,
    required this.controlsVisible,
    required this.navigation,
    required this.isAutoPaging,
    required this.dayNightIcon,
    required this.dayNightTooltip,
    required this.onOpenDrawer,
    required this.onTts,
    required this.onTimedTts,
    required this.onStopTts,
    required this.onInterface,
    required this.onAdvanced,
    required this.onAutoPage,
    required this.onToggleDayNight,
    required this.onReplaceRule,
    required this.onPrevChapter,
    required this.onNextChapter,
    required this.onScrubStart,
    required this.onScrubbing,
    required this.onScrubEnd,
    this.progressListenable,
    this.sleepTimer,
    this.ttsPhase = ReaderTtsPhase.idle,
    this.onHidden,
    this.horizontalInset = AppGrouped.margin,
    this.onAutoPageSettings,
    this.onReplaceRuleSettings,
    this.onDayNightSettings,
    this.built,
  });

  /// 選單建到第幾塊：上方那排圓鈕輪到了才建（[ReaderMenuLayout.buttonsPiece]）。
  final ValueListenable<int>? built;

  /// 左右離畫面邊的距離；正文欄照每行字數收窄時對齊正文的左右邊。
  final double horizontalInset;

  /// 膠囊內容離上緣的距離。
  static const double _panelTopPadding = AppSpacing.md;

  /// 膠囊的內距：上緣到拖動條圓鈕、圖示標籤到下緣看起來一樣寬。漫畫閱讀器
  /// 的下方選單也用它。
  static const EdgeInsets panelPadding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    _panelTopPadding,
    AppSpacing.sm,
    AppSpacing.md,
  );

  /// 拖動條圓鈕的半徑（直徑 26）。
  static const double _thumbRadius = 13;

  /// 選單開著；只有滑動那一層聽它（見 [ReaderMenuEntrance]）。
  final ValueListenable<bool> controlsVisible;
  final ReaderChapterNavigationState navigation;
  final bool isAutoPaging;
  final IconData dayNightIcon;
  final String dayNightTooltip;
  final VoidCallback onOpenDrawer;
  final VoidCallback onTts;

  /// 定時鍵：沒在朗讀時點一下，照記住的定時開始朗讀；朗讀中或暫停中長按，
  /// 暫停或繼續（和朗讀面板的播放列同一個切換）。
  final VoidCallback onTimedTts;
  final VoidCallback onInterface;
  final VoidCallback onAdvanced;
  final VoidCallback onAutoPage;
  final VoidCallback onToggleDayNight;
  final VoidCallback onReplaceRule;

  /// 圓鈕長按：開那顆鈕的完整設定頁（自動翻頁→閱讀偏好、替換規則→規則
  /// 管理、日夜切換→外觀與主題）；定時朗讀鈕長按是暫停或繼續（[onTimedTts]）。
  final VoidCallback? onAutoPageSettings;
  final VoidCallback? onReplaceRuleSettings;

  /// 定時朗讀鈕在朗讀中或暫停中點一下：結束朗讀。
  final VoidCallback onStopTts;
  final VoidCallback? onDayNightSettings;
  final VoidCallback onPrevChapter;
  final VoidCallback onNextChapter;
  final ValueChanged<double> onScrubStart;
  final ValueChanged<double> onScrubbing;
  final ValueChanged<double> onScrubEnd;

  /// 章內進度的窄通道；未拖動時拖動條跟隨此值即時顯示。
  final ValueListenable<ProgressSnapshot?>? progressListenable;

  /// 朗讀定時；朗讀還沒準備好時為 null，定時鍵灰著（ADR 0059）。
  final SleepTimer? sleepTimer;
  final ReaderTtsPhase ttsPhase;

  /// 收起動畫播完、選單完全移出畫面時呼叫（見 [ReaderMenuEntrance]）。
  final VoidCallback? onHidden;

  @override
  Widget build(BuildContext context) {
    final menuStyle = ReaderMenuStyle.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return ReaderMenuEntrance(
      visible: controlsVisible,
      edge: AxisDirection.down,
      onHidden: onHidden,
      // 玻璃元件的亮邊與陰影取自選單配色推導的主題，而非 App 主題。
      child: DerivedTheme(
        derive: ReaderMenuStyle.menuThemeOf,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalInset,
            0,
            horizontalInset,
            bottomInset + AppSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FramePiece(
                index: ReaderMenuLayout.buttonsPiece,
                built: built,
                child: ReaderMenuLayout.recoloured(
                  ReaderMenuLayout.lastBatch,
                  _buildFloatingButtons(context, menuStyle),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              GlassSurface(
                borderRadius: AppRadius.cardXl,
                tint: menuStyle.glassTintOf(context),
                grouped: false,
                child: Stack(
                  children: [
                    Padding(
                      padding: panelPadding,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildChapterSlider(context, menuStyle),
                          const SizedBox(height: AppSpacing.xs),
                          _buildMainActions(context, menuStyle),
                        ],
                      ),
                    ),
                    _buildScrubLabel(context, menuStyle),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 膠囊上方的圓形玻璃按鈕（自動翻頁、替換規則、定時朗讀、日夜切換）。
  Widget _buildFloatingButtons(
    BuildContext context,
    ReaderMenuStyle menuStyle,
  ) {
    final tint = menuStyle.glassTintOf(context);
    final actions = <Widget>[
      GlassIconButton(
        icon: Icons.auto_stories_outlined,
        tooltip: isAutoPaging ? '結束自動翻頁' : '開始自動翻頁',
        tint: isAutoPaging
            ? Color.alphaBlend(menuStyle.accentMuted, tint)
            : tint,
        color: isAutoPaging ? menuStyle.accent : menuStyle.foreground,
        onPressed: onAutoPage,
        onLongPress: onAutoPageSettings,
      ),
      GlassIconButton(
        icon: Icons.find_replace,
        tooltip: '替換規則',
        tint: tint,
        color: menuStyle.foreground,
        onPressed: onReplaceRule,
        onLongPress: onReplaceRuleSettings,
      ),
      if (sleepTimer case final timer?)
        SleepTimerButton(
          timer: timer,
          tooltip: ttsPhase == ReaderTtsPhase.idle ? '定時朗讀' : '結束朗讀',
          tint: tint,
          color: menuStyle.foreground,
          accent: menuStyle.accent,
          accentMuted: menuStyle.accentMuted,
          // 沒在朗讀：點一下開始；朗讀中或暫停中：點一下結束，長按暫停或繼續。
          onPressed: ttsPhase == ReaderTtsPhase.idle ? onTimedTts : onStopTts,
          onLongPress: ttsPhase == ReaderTtsPhase.idle ? null : onTimedTts,
          longPressLabel: switch (ttsPhase) {
            ReaderTtsPhase.idle => null,
            ReaderTtsPhase.reading => '暫停朗讀',
            ReaderTtsPhase.paused => '繼續朗讀',
          },
        )
      else
        GlassIconButton(
          icon: Icons.timer_outlined,
          tooltip: '定時朗讀',
          tint: tint,
          color: menuStyle.foreground,
          onPressed: null,
        ),
      GlassIconButton(
        icon: dayNightIcon,
        tooltip: dayNightTooltip,
        tint: tint,
        color: menuStyle.foreground,
        onPressed: onToggleDayNight,
        onLongPress: onDayNightSettings,
      ),
    ];
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: actions,
    );
  }

  /// 選單裡拖動條的樣式（Telegram 式：細圓角軌道、帶柔和陰影的大圓鈕，
  /// 無光暈與刻度）；漫畫閱讀器的「本話第幾張」也用它。
  static SliderThemeData sliderThemeOf(
    BuildContext context,
    ReaderMenuStyle menuStyle,
  ) {
    final track = menuStyle.mutedForeground.withValues(alpha: 0.24);
    return SliderTheme.of(context).copyWith(
      trackHeight: 4,
      trackShape: const RoundedRectSliderTrackShape(),
      thumbShape: const RoundSliderThumbShape(
        enabledThumbRadius: _thumbRadius,
        disabledThumbRadius: _thumbRadius,
        elevation: 2,
        pressedElevation: 4,
      ),
      overlayShape: SliderComponentShape.noOverlay,
      overlayColor: Colors.transparent,
      tickMarkShape: SliderTickMarkShape.noTickMark,
      activeTrackColor: menuStyle.accent,
      inactiveTrackColor: track,
      thumbColor: AppPalette.paper50,
      disabledActiveTrackColor: track,
      disabledInactiveTrackColor: track,
      disabledThumbColor: Color.alphaBlend(track, AppPalette.paper50),
    );
  }

  Widget _buildChapterSlider(BuildContext context, ReaderMenuStyle menuStyle) {
    final canScrub = navigation.chapterCount > 0;

    return Row(
      children: [
        _chapterJumpButton(
          '上一章',
          () => navigation.canNavigateToPrev,
          onPrevChapter,
          menuStyle,
        ),
        Expanded(
          child: SliderTheme(
            data: sliderThemeOf(context, menuStyle),
            child: SizedBox(
              // 圓鈕本身 26，觸控高度維持 44。
              height: AppGlass.buttonSize,
              child: _buildProgressSlider(canScrub),
            ),
          ),
        ),
        _chapterJumpButton(
          '下一章',
          () => navigation.canNavigateToNext,
          onNextChapter,
          menuStyle,
        ),
      ],
    );
  }

  /// 拖動時的「本章 n/10」：疊在膠囊上緣到圓鈕頂端之間原有的空白裡，
  /// 不佔版面，膠囊、上方圓鈕與亮度條都不動；按下淡入、放開淡出
  /// （[AppMotion.fade]），淡出時留著最後的數字。
  Widget _buildScrubLabel(BuildContext context, ReaderMenuStyle menuStyle) {
    const gapAboveThumb =
        _panelTopPadding + AppGlass.buttonSize / 2 - _thumbRadius;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Positioned(
      top: gapAboveThumb / 2,
      left: 0,
      right: 0,
      child: IgnorePointer(
        // 讀屏由拖動條自己念出同樣的「本章 n/10」。
        child: ExcludeSemantics(
          child: ValueListenableBuilder<ReaderScrubState>(
            valueListenable: navigation.scrub,
            builder: (context, scrub, _) => AnimatedOpacity(
              opacity: scrub.isScrubbing ? 1 : 0,
              duration: reduceMotion ? Duration.zero : AppMotion.fade,
              curve: AppMotion.fadeCurve,
              // 以文字中線對齊空白的中線，字級放大時往上下兩側長。
              child: FractionalTranslation(
                translation: const Offset(0, -0.5),
                child: UiText(
                  '本章 ${(scrub.percent / 10).round()}/10',
                  textAlign: TextAlign.center,
                  style: AppTextStyles.labelXs.copyWith(
                    color: menuStyle.mutedForeground,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterJumpButton(
    String label,
    bool Function() enabled,
    VoidCallback onPressed,
    ReaderMenuStyle menuStyle,
  ) {
    return _ChapterJumpButton(
      current: navigation.current,
      enabled: enabled,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: menuStyle.foreground,
        disabledForegroundColor: menuStyle.foreground.withValues(
          alpha: AppDisabled.opacity,
        ),
        // 字級沿用 TextButton 預設的 labelLarge（主題裡就是 uiSm），自己帶
        // textStyle 會蓋掉主題的字族。
        padding: _jumpPadding,
        minimumSize: const Size(AppGlass.buttonSize, AppGlass.buttonSize),
        shape: const StadiumBorder(),
      ),
      label: label,
    );
  }

  /// 拖動條表示「本章內進度」，與資訊列同樣切成十等份：未拖動時跟隨
  /// 閱讀進度（經 progressListenable 窄通道，不觸發整頁 rebuild）；
  /// 拖動跨檔位時由外層做預覽跳轉，放開才落定存進度；放開到跳轉做完之前
  /// 停在選定的位置（[ReaderScrubState.holdsSlider]）。
  Widget _buildProgressSlider(bool canScrub) {
    return ListenableBuilder(
      listenable: Listenable.merge([navigation.scrub, progressListenable]),
      builder: (context, _) {
        return _progressSlider(
          context,
          canScrub,
          currentPercent: progressListenable?.value?.chapterPercent ?? 0,
        );
      },
    );
  }

  Widget _progressSlider(
    BuildContext context,
    bool canScrub, {
    required double currentPercent,
  }) {
    final scrub = navigation.scrub.value;
    final value = (scrub.holdsSlider ? scrub.percent : currentPercent)
        .clamp(0.0, 100.0)
        .toDouble();
    return Semantics(
      label: context.ui('本章進度'),
      child: Slider(
        value: value,
        min: 0,
        max: 100,
        divisions: 10,
        // 讀屏念出「本章 n/10」，和拖動時的提示一致，而不只是百分比。
        semanticFormatterCallback: (v) =>
            context.ui('本章 ${(v / 10).round()}/10'),
        onChangeStart: canScrub ? onScrubStart : null,
        onChanged: canScrub ? onScrubbing : null,
        onChangeEnd: canScrub ? onScrubEnd : null,
      ),
    );
  }

  /// 膠囊內的主功能：圖示加小字標籤，按下微縮而不鋪水波紋。
  ///
  /// 頭尾兩個對齊拖動條兩側「上一章」「下一章」的中線，中間兩個等距；可點
  /// 的範圍各到相鄰兩個的正中間，沒有點不到的空隙。
  Widget _buildMainActions(BuildContext context, ReaderMenuStyle menuStyle) {
    final actions = [
      (Icons.format_list_bulleted_rounded, '目錄', onOpenDrawer),
      (Icons.record_voice_over_outlined, '朗讀', onTts),
      (Icons.format_paint_outlined, '排版', onInterface),
      (Icons.tune_rounded, '進階', onAdvanced),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        // 字放大到按鈕比四等份還寬時照四等份排。
        final width = math.min(
          _jumpButtonWidthOf(context),
          constraints.maxWidth / actions.length,
        );
        final gap =
            (constraints.maxWidth - width * actions.length) /
            (actions.length - 1);
        return Row(
          children: [
            for (final (i, (icon, label, onTap)) in actions.indexed)
              Expanded(
                // 兩端只有一側有鄰居，各少半個間隔。
                flex: _isEnd(i, actions.length)
                    ? ((width + gap / 2) * 100).round()
                    : ((width + gap) * 100).round(),
                child: ReaderMenuIcon(
                  icon: icon,
                  label: label,
                  onTap: onTap,
                  menuStyle: menuStyle,
                  inset: EdgeInsets.only(
                    left: i == 0 ? 0 : gap / 2,
                    right: i == actions.length - 1 ? 0 : gap / 2,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  static bool _isEnd(int index, int count) => index == 0 || index == count - 1;

  /// 「上一章」「下一章」按鈕的內距；字級沿用 [TextButton] 預設的 labelLarge。
  static const EdgeInsets _jumpPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
  );

  /// 「上一章」「下一章」按鈕的寬度（兩顆字數一樣）。
  static double _jumpButtonWidthOf(BuildContext context) => math.max(
    AppGlass.buttonSize,
    GroupedItemShape.textSize(
          context,
          context.ui('上一章'),
          style: Theme.of(context).textTheme.labelLarge!,
          maxWidth: double.infinity,
          maxLines: 1,
        ).width +
        _jumpPadding.horizontal,
  );
}

/// 下方選單膠囊裡的一個主功能：圖示加小字標籤，按下微縮而不鋪水波紋。
class ReaderMenuIcon extends StatelessWidget {
  const ReaderMenuIcon({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.menuStyle,
    this.inset = EdgeInsets.zero,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final ReaderMenuStyle menuStyle;

  /// 圖示與標籤在可點範圍裡讓開多少。
  final EdgeInsets inset;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      // 排除子語意也排除了 PressScale 的點擊：讀屏的點擊接在這裡。
      onTap: onTap,
      child: PressScale(
        onTap: onTap,
        child: Padding(
          padding: inset + const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: menuStyle.foreground, size: 24),
              const SizedBox(height: AppSpacing.xs),
              UiText(
                label,
                style: AppTextStyles.uiXs.copyWith(color: menuStyle.foreground),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 上一章／下一章：自己聽目前這一章，只有「能不能按」真的變了（到了第一章
/// 或最後一章）才重建；捲動途中一般的換章不動它。
class _ChapterJumpButton extends StatefulWidget {
  const _ChapterJumpButton({
    required this.current,
    required this.enabled,
    required this.onPressed,
    required this.style,
    required this.label,
  });

  final ValueListenable<int> current;
  final bool Function() enabled;
  final VoidCallback onPressed;
  final ButtonStyle style;
  final String label;

  @override
  State<_ChapterJumpButton> createState() => _ChapterJumpButtonState();
}

class _ChapterJumpButtonState extends State<_ChapterJumpButton> {
  late bool _enabled = widget.enabled();

  @override
  void initState() {
    super.initState();
    widget.current.addListener(_sync);
  }

  @override
  void didUpdateWidget(_ChapterJumpButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.current, widget.current)) {
      oldWidget.current.removeListener(_sync);
      widget.current.addListener(_sync);
    }
    _enabled = widget.enabled();
  }

  @override
  void dispose() {
    widget.current.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    final enabled = widget.enabled();
    if (enabled != _enabled) setState(() => _enabled = enabled);
  }

  @override
  Widget build(BuildContext context) {
    return PressScaleButton(
      builder: (_, states) => TextButton(
        statesController: states,
        onPressed: _enabled ? widget.onPressed : null,
        style: PressScaleButton.style.merge(widget.style),
        child: UiText(widget.label),
      ),
    );
  }
}
