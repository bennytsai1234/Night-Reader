import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Primitive color palette — 夜讀 (Yè Dú) Design Tokens
class AppPalette {
  AppPalette._();

  // Pigments
  static const Color cinnabar = Color(0xFF7E2E2A); // primary light
  static const Color cinnabarDark = Color(0xFFD67B6E); // primary dark
  static const Color tea = Color(0xFF8A6F3A); // warning light
  static const Color teaDark = Color(0xFFC7A867); // warning dark
  static const Color azurite = Color(0xFF4B6E8C); // info light
  static const Color azuriteDark = Color(0xFF8FB0C9); // info dark
  static const Color rust = Color(0xFFB0463A); // danger light
  static const Color rustDark = Color(0xFFD98B7E); // danger dark
  static const Color moss = Color(0xFF5F7355); // success light
  static const Color mossDark = Color(0xFF9DB38F); // success dark
  static const Color gold = Color(0xFFB6914A); // highlight
  static const Color aubergine = Color(0xFF6B5570); // cover pigment

  // Paper (Light mode surfaces)
  static const Color paper50 = Color(0xFFFFFBF2);
  static const Color paper100 = Color(0xFFFAF5E9);
  static const Color paper400 = Color(0xFFDCD2BD);

  // Ink (Dark mode surfaces & text)
  static const Color ink50 = Color(0xFFF4EDD7);
  static const Color ink100 = Color(0xFFC8C0AC);
  static const Color ink200 = Color(0xFF8A8473);
  static const Color ink300 = Color(0xFF5F5A4D);
  static const Color ink500 = Color(0xFF2A271E);
  static const Color ink600 = Color(0xFF1A1612);
  static const Color ink700 = Color(0xFF100D0A);
}

/// Spacing scale (logical pixels).
class AppSpacing {
  AppSpacing._();
  static const double xs = 4.0;
  static const double sm = 6.0;
  static const double md = 10.0;
  static const double lg = 14.0;
  static const double xl = 20.0;
  static const double xxl = 28.0;
  static const double xxxl = 40.0;
}

/// 不能按的鈕、選單項目與清單列：
/// 不管原本是強調色、危險色還是一般字色，文字與圖示一律換成一般字色，再降到
/// [opacity]。顏色用 `context.disabledForeground`；整個元件灰掉時包
/// [DisabledDim]，裡面的強調色、危險色同樣先換成一般字色。
class AppDisabled {
  AppDisabled._();
  static const double opacity = 0.4;
}

/// 把整塊降到 [AppDisabled.opacity] 的停用外觀。裡面自己會灰掉的元件（開關、
/// 用 `context.disabledForeground` 的字與圖示）從 [covers] 得知外面已經灰掉，
/// 不再降一次，灰掉全 App 只有一種深淺。
class DisabledDim extends StatelessWidget {
  const DisabledDim({super.key, this.disabled = true, required this.child})
    : _sliver = false;

  /// 會捲清單裡的一段（[child] 是 sliver）。
  const DisabledDim.sliver({
    super.key,
    this.disabled = true,
    required Widget sliver,
  }) : child = sliver,
       _sliver = true;

  final bool disabled;
  final Widget child;
  final bool _sliver;

  /// [context] 是否在已經灰掉的 [DisabledDim] 裡。
  static bool covers(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DisabledDimScope>()?.dimmed ??
      false;

  @override
  Widget build(BuildContext context) {
    final dimmed = disabled || covers(context);
    final opacity = disabled ? AppDisabled.opacity : 1.0;
    final scoped = _DisabledDimScope(dimmed: dimmed, child: child);
    return _sliver
        ? SliverOpacity(opacity: opacity, sliver: scoped)
        : Opacity(opacity: opacity, child: scoped);
  }
}

class _DisabledDimScope extends InheritedWidget {
  const _DisabledDimScope({required this.dimmed, required super.child});

  final bool dimmed;

  @override
  bool updateShouldNotify(_DisabledDimScope oldWidget) =>
      dimmed != oldWidget.dimmed;
}

/// Border-radius tokens.
class AppRadius {
  AppRadius._();
  static const double xs = 4.0;
  static const double sm = 6.0;
  static const double md = 10.0;
  static const double lg = 14.0;
  static const double xl = 20.0;
  static const double pill = 999.0;

  static const BorderRadius cardXs = BorderRadius.all(Radius.circular(xs));
  static const BorderRadius cardSm = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius cardMd = BorderRadius.all(Radius.circular(md));
  static const BorderRadius cardLg = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius cardXl = BorderRadius.all(Radius.circular(xl));
  static const BorderRadius pillShape = BorderRadius.all(Radius.circular(pill));
  static const BorderRadius topSheetXl = BorderRadius.vertical(
    top: Radius.circular(xl),
  );
}

/// 分組清單幾何（Telegram iOS inset-grouped 清單的紙墨版本）。
class AppGrouped {
  AppGrouped._();

  /// 分組卡片與螢幕左右的距離；組標題、說明文字與列內文字也以此對齊。
  static const double margin = 16.0;

  /// 列內左右內距。
  static const double rowPadding = 16.0;

  /// 單行列的高度：不分有沒有圖示、開關、步進或打勾，全 App 一種。點擊範圍
  /// 至少多大是另一回事，用 [AppGlass.buttonSize]。
  static const double rowMinHeight = 48.0;

  /// 帶副標的列最小高度。
  static const double rowTallMinHeight = 60.0;

  /// 分組之間的垂直間距，也是捲到底時最後一組到底部的距離；和頁首的
  /// [AppGlass.headerGap] 同一段，一頁只有一種間距。
  static const double sectionGap = AppGlass.headerGap;

  /// 分組卡片圓角。
  static const double radius = AppRadius.lg;
  static const BorderRadius cardRadius = AppRadius.cardLg;

  /// 列首上色圖示方塊。
  static const double iconTile = 29.0;
  static const double iconTileRadius = 7.0;
  static const double iconGap = 14.0;

  /// 列內上下內距：帶 [iconTile] 的單行列剛好是 [rowMinHeight]。
  static const double rowInset = (rowMinHeight - iconTile) / 2;

  /// 有列首圖示時分隔線從文字起點開始。
  static const double separatorIndentWithIcon = rowPadding + iconTile + iconGap;
}

/// 浮動玻璃元件（分頁列、圓形按鈕、選單）的幾何與材質參數。
class AppGlass {
  AppGlass._();

  /// 浮動分頁列的高度與搜尋鈕大小照使用者選的 `TabBarLook`；這裡是不跟著
  /// 變的部分：分頁項與分頁列邊緣的內距、分頁列與搜尋鈕之間的距離。
  static const double tabInnerInset = 4.0;
  static const double tabBarGap = 8.0;

  /// 浮在清單底部的工具列（書源管理的批次動作列）的高度。
  static const double toolbarHeight = 44.0;

  /// 分頁列與螢幕底部系統區之間的距離。
  static const double tabBarBottomGap = 8.0;

  /// 圓形玻璃按鈕。
  static const double buttonSize = 44.0;

  /// 導航頁首的節奏：圓鈕到狀態列
  /// 的字、圓鈕到第一個內容都是這一段。頁首遮罩在圓鈕下緣以下的這一段淡出，
  /// 第一個內容接在淡出的下面。
  static const double headerGap = AppSpacing.lg;

  /// 導航頁首工具列：狀態列的字下面先空 [headerGap]，接著一列圓鈕。從狀態列
  /// 下緣算要再扣 [statusBarSlack]。
  static const double headerToolbarHeight = headerGap + buttonSize;

  /// 狀態列的字（時間、電量）下緣到狀態列下緣的空白；頁首從字下面量起，
  /// 整個往上收這一段（ADR 0075）。有鏡頭挖孔的手機狀態列特別高（Pixel 9
  /// 是 54），字只佔中間。由 `StatusBarStableInset` 照這台的狀態列高度設定，
  /// 頁首的 `preferredSize` 拿不到 context，所以放在這裡；沒有它的測試是 0。
  static double statusBarSlack = 0;

  /// Android 把狀態列的字垂直置中，字約 10 高：字的下緣在狀態列一半再
  /// 往下 5。
  static double statusBarSlackOf(double statusBarHeight) =>
      math.max(0.0, statusBarHeight / 2 - 5);

  /// 頁首遮罩下緣的淡出，接在工具列（與附加列）下面。
  static const double headerFadeHeight = headerGap;

  /// 只有一列圓鈕的頁首下緣（淡出的下緣），從螢幕頂端算；第一個內容接在
  /// 這裡。[statusBarHeight] 是 `MediaQuery.paddingOf(context).top`。
  static double headerBottomOf(double statusBarHeight) =>
      statusBarHeight - statusBarSlack + headerToolbarHeight + headerFadeHeight;

  /// 底部面板的頁首列：面板裡看得到的圓鈕 32（`PanelButtons.size`）上下
  /// 各空 [headerGap]，和頁首一樣上下一樣；第一張卡接在它下面。
  static const double sheetHeaderHeight = 32.0 + headerGap * 2;

  /// 浮動分頁列後方的由下往上漸隱，與頁首下緣的漸隱對稱。
  static const double tabBarFadeHeight = headerFadeHeight;

  /// 模糊與色調透明度由使用者選擇的 `GlassStrength`（app_chrome.dart）決定。
  static const double hairline = 0.5;

  /// 玻璃漫射陰影伸出外框的最遠距離：`GlassSurface` 的陰影模糊半徑 24
  /// 換成 σ ≈ 14.4，3σ ≈ 43，加上往下 6 的位移。滑出畫面的玻璃多移這一段，
  /// 陰影才不會留在螢幕邊緣。
  static const double shadowReach = 50.0;

  /// 情境選單寬度與列高。
  static const double menuWidth = 250.0;
  static const double menuRowHeight = 44.0;
  static const double menuShortcutHeight = 40.0;

  /// 捷徑列文字的起點，和選單其他列的文字起點同一條線。
  static const double menuShortcutInset = AppGrouped.rowPadding;
}

/// 動畫節奏表：全 App 的動畫時長、動畫曲線與預留停頓都在這裡，每一種動作
/// 一個名字；每一處動畫只引用這裡的名字，不自己寫數字或曲線。
/// 新動畫先從這裡挑，沒有合用的先在這裡加。
///
/// 按用途分七類（換頁、骨架、等資料、動畫中不回收記憶體、換場、面板、捲動）
/// 加按下回饋。兩段動作串在一起、靠長短關係成立的，在各自的說明寫誰要比誰長、
/// 為什麼，能由另一個名字推出來的就推出來；`test/shared/theme/app_motion_test.dart` 逐項核對
/// 數字與這些關係。
///
/// 刻意照來源 App、不放進這張表的（改它們要改各自的檔案）：
/// - 七種換頁的時長與曲線照來源 App（`AppPageTransition`，
///   `lib/shared/navigation/app_page_transition.dart`、`transition_poses.dart`，
///   ADR 0020）。
/// - 拖曳返回送完 0.05–0.2 秒、彈回 0.1 秒，照 Telegram（`BackSwipe`，
///   `lib/shared/navigation/back_swipe.dart`）。
/// - 閱讀器翻頁的「快」「慢」是讀者選的翻頁速度
///   （`lib/features/reader/features/settings/reader_page_turn_speed.dart`）；
///   「標準」是 [readerPageTurnNormal]。
/// - 跟著手指速度的甩動照 Mihon、用 `Curves.decelerate`：拖曳溢出文字放開後
///   300ms（`lib/shared/widgets/text/drag_overflow_text.dart`）、漫畫放大時
///   左右甩 400ms 與縮放 200ms（`lib/features/comic_reader/comic_strip_view.dart`）。
class AppMotion {
  AppMotion._();

  // ─── 換頁 ───────────────────────────────────────────────────────────
  // 時長與曲線由所選的換頁動畫決定（見上面的例外）；這裡只有換頁前的停頓：
  // 分頁切換第一次進還沒預先建好的分頁停 [stillGap]，之後不停（#268）。分頁列膠囊用
  // [spring]，和頁面各走各的時間線。

  // ─── 骨架 ───────────────────────────────────────────────────────────

  /// 骨架長出與骨架換場：由左而右，每個位置照 [fadeCurve]（ADR 0024、0025）。
  /// 開 App 的定格換場、閱讀器掀紙、一般頁面骨架換成內容都用這一格。
  static const Duration skeletonReveal = Duration(milliseconds: 600);

  /// 骨架長出與換成內容共用。右緣晚整段 [skeletonReveal] 的三成開始。
  static const double skeletonSweepLag = 0.3;

  /// 由左而右寫出來的進度等速往前，快慢由每一格自己的 [fadeCurve] 給。
  static const Curve sweepProgress = Interval(0, 1);

  /// 骨架載入的呼吸脈動：一次由深到淺（往返一輪 [skeletonBreathCycle]）。比
  /// [fade] 慢六倍以上，讀起來是安靜的等待，不像閃爍。
  static const Duration skeletonPulse = Duration(milliseconds: 800);

  /// 骨架呼吸一輪：由深到淺、再由淺到深各一段 [skeletonPulse]。一般頁面與
  /// 漫畫閱讀器紙上的骨架用（文字閱讀器的紙不呼吸，ADR 0097）。
  static final Duration skeletonBreathCycle = skeletonPulse * 2;

  /// 開 App 的骨架呼吸由深到淺一次的時間；一口氣是它的兩倍（[launchBreathCycle]）。
  /// 每個位置 0.3 秒變淺、右邊晚 0.3 秒（ADR 0025）。
  static const Duration launchBreath = Duration(milliseconds: 300);

  /// 開 App 的骨架呼吸一輪。
  static final Duration launchBreathCycle = launchBreath * 2;

  /// 開始呼吸後多久開始收住：呼吸半輪，收住時每個位置再把這一口氣呼完，
  /// 每個位置剛好呼一口（使用者 2026-10-23 選「固定停一口氣」）。
  static const Duration launchBreathPause = launchBreath;

  /// 會呼吸的紙（[VeilRhythm.breathes]，漫畫閱讀器）上的骨架長完先停在最深
  /// 多久：內容在這段內好就不呼吸、直接掀紙，超過才呼吸（ADR 0037 補充）。
  /// 比 [stillGap] 長，讓內容有時間好。
  static const Duration readerVeilRest = Duration(milliseconds: 500);

  // ─── 閱讀器開書與跳章（乙） ─────────────────────────────────────────
  // 書架開書與閱讀器裡跳章用同一套做法，全部在這一格。

  /// 閱讀器開書與跳章的做法，見 [ReaderOpening]。
  static const ReaderOpening readerOpening = ReaderOpening(
    prefetchOnTap: true,
    loadingFillsFrame: true,
    veil: VeilRhythm(skeletonGrows: false, breathes: false),
    framesBeforeReveal: 1,
  );

  /// 漫畫閱讀器的紙：骨架由左長出，長完停 [readerVeilRest] 還沒好才呼吸。
  static const VeilRhythm comicVeil = VeilRhythm(
    skeletonGrows: true,
    breathes: true,
  );

  // ─── 等資料 ─────────────────────────────────────────────────────────

  /// 換場前最多等封面解碼多久（`CoverWait.brief`：發現的書單等頁面）。等待時
  /// 骨架照常呼吸；再久就寧可讓還沒好的封面晚點各自淡入，不讓整頁卡在
  /// 骨架。開 App 的書架不設上限（ADR 0031）。
  static const Duration revealCoverWait = Duration(milliseconds: 300);

  /// 預留停頓：主執行緒的一段重工作在靜止的畫面上做完後，隔這麼久才播下一段
  /// 動畫，動畫的每一幀都不和工作擠在一起（ADR 0036 第 2 條、ADR 0037 策略一）。
  /// 要比 [latencySettle] 短：兩段動畫之間的停頓不能讓動畫中不回收記憶體的開關
  /// 放開。
  static const Duration stillGap = Duration(milliseconds: 100);

  // ─── 動畫中不回收記憶體 ─────────────────────────────────────────────
  // 有動畫在播（或手指拖著畫面在動）時，Dart 先不做舊生區的記憶體回收，靜止後
  // 才補做，回收的一次停頓就不會落在動畫裡（`AnimationLatency`，ADR 0036）。
  // 全 App 只有這一個開關，開 App 的進場也經它。

  /// 畫面靜止多久才放開：動畫停了之後再過這麼久，Dart 才補做延後的回收。要比
  /// [stillGap] 長，兩段動畫之間的預留停頓才不會讓開關放開、又在下一段動畫前
  /// 開始標記；也要夠短，使用者停手後回收很快補上。
  static const Duration latencySettle = Duration(milliseconds: 500);

  // ─── 換場 ───────────────────────────────────────────────────────────

  /// 淡入淡出（Telegram 0.25s easeInOut）：內容、封面、角標、空態、玻璃與提示框
  /// 的淡，原地換內容整片淡。
  static const Duration fade = Duration(milliseconds: 250);
  static const Curve fadeCurve = AppCurves.easeInOut;

  /// 分頁選取指示、按壓回彈、書卡移位等彈簧動畫（Telegram spring 0.4s）。
  static const Duration spring = Duration(milliseconds: 400);
  static const Curve springCurve = AppSpringCurve();

  // 選取膠囊（`LensMotion`：切換島與分段切換）。按下浮起、跟手、放手滑到定位
  // 用同一條彈簧，和 [springCurve] 一樣快、一樣輕微回彈，差在中途換目標時
  // 接得住當下的速度。

  /// 膠囊彈簧的快慢與阻尼。
  static final double lensOmega =
      AppSpringCurve.omega *
      Duration.microsecondsPerSecond /
      spring.inMicroseconds;
  static final double lensDamping = 1 - (springCurve as AppSpringCurve).bounce;

  /// 膠囊拉長壓扁與彈回：比位移慢、回彈比較明顯，看得出重量（Telegram iOS
  /// 的 0.444 秒、阻尼 0.56）。
  static const double lensFlexOmega = 2 * math.pi / 0.444;
  static const double lensFlexDamping = 0.56;

  /// 加速時沿移動方向最多拉長一成二、同時最多壓扁百分之八；慢下來時反過來，
  /// 比較輕。
  static const double lensStretch = 0.12;
  static const double lensSquash = 0.08;

  /// 手指在頁面上左右滑時膠囊只跟著走，形變只留三成五；分段切換的膠囊小，
  /// 形變減半。
  static const double lensSwipeFlex = 0.35;
  static const double lensSmallFlex = 0.5;

  /// 浮起時四邊各往外長多少：切換島與分段切換。都比各自的內距小，不碰到邊。
  static const double lensLift = 3;
  static const double lensSmallLift = 1;

  /// 放手或點了別格，膠囊一路浮著滑過去，離終點剩幾分之一格時開始落下。
  static const double lensTouchdown = 0.1;

  /// 浮起的膠囊底下，圖示與字最多放大多少。
  static const double lensMagnify = 0.1;

  /// 在切換島上按住不動多久，頁面開始跟著膠囊走。
  static const Duration lensHold = Duration(milliseconds: 200);

  /// 放手時照手指的速度往前估多久，決定停在哪一格。
  static const Duration lensThrow = Duration(milliseconds: 100);

  /// 過了兩格的中線再多走幾分之一格才算跨過去。
  static const double lensCrossMargin = 0.06;

  /// 拖著切換時，頁面落後膠囊多久：島上一格約 90、頁面一格約 390，手指的微抖
  /// 放大四倍，要在這段時間裡吃掉。
  static const Duration lensPageLag = Duration(milliseconds: 60);

  /// 膠囊離分頁中央幾分之一格以內，頁面定在那個分頁上不動。
  static const double lensPageRest = 0.1;

  /// 書卡移位時淡入的曲線：淡入（[fade]）比移位的彈簧（[spring]）短，在移位的
  /// 前段完成，新書淡入與移動同時到位。要 [fade] 不比 [spring] 長。
  static final Curve cardShiftFadeCurve = Interval(
    0,
    fade.inMicroseconds / spring.inMicroseconds,
    curve: fadeCurve,
  );

  // 底部提示（ADR 0099）：進場走 [spring]，收起走 [fade]。

  /// 從定位下方多遠浮上來。看得出從下面來，又碰不到書架的分頁列。
  static const double noticeRise = 14;

  /// 收起時沉下去多遠。
  static const double noticeSink = 6;

  /// 淡入比浮上來早四分之一結束，最後一小段只剩位置在收尾。
  static const Curve noticeFadeInCurve = Interval(
    0,
    0.75,
    curve: AppCurves.easeOut,
  );

  /// 換下一則時長條不動、只換字，在 [spring] 的前 [fade] 內換完。
  static final Curve noticeTextCurve = cardShiftFadeCurve;

  /// 書架網格與列表互換、換排序：先停 [stillGap] 讓新清單在靜止的畫面上建好，
  /// 再淡 [fade]，總長是兩者相加（ADR 0037 策略一）。
  static final Duration viewSwitchFade = fade + stillGap;

  /// 交叉淡化前面那段靜止佔總長的比例。
  static final double _viewSwitchHold =
      stillGap.inMicroseconds / viewSwitchFade.inMicroseconds;

  /// 交叉淡化兩邊的曲線：都等前面那段靜止過了才淡，看得見的淡化仍是 [fade]。
  static final Curve viewSwitchInCurve = Interval(
    _viewSwitchHold,
    1,
    curve: fadeCurve,
  );
  static final Curve viewSwitchOutCurve = Interval(
    0,
    1 - _viewSwitchHold,
    curve: fadeCurve,
  );

  /// 同一個位置換一段文字：舊的先退完，新的才進來，兩段字不疊在一起看不清。
  static const Curve textSwapInCurve = Interval(0.4, 1, curve: fadeCurve);
  static const Curve textSwapOutCurve = Interval(0.6, 1, curve: fadeCurve);

  /// 從玻璃選單選了換排序之後，等選單收完（[glassMenuExit]）再靜止 [stillGap]，
  /// 才開始換內容；重的工作在這段靜止裡做完，接著的 [viewSwitchFade] 才不被
  /// 打斷。
  static final Duration viewSwitchWait = glassMenuExit + stillGap;

  /// 同一處換一整組卡片（AI 工作做完換成結果）：舊的退到一半新的就進來，
  /// 中間沒有整片空白的一格；交會時兩邊都淡，字不會疊成看不清的一團。
  static const Curve stageSwapInCurve = Interval(0.2, 1, curve: fadeCurve);
  static const Curve stageSwapOutCurve = Interval(0.4, 1, curve: fadeCurve);

  /// AI 工作的步驟之間那條線：上一步做完，先走完它下面那半截，再接著走進
  /// 下一步，兩截接成一筆（各佔 [spring] 的一半）。
  static const Curve stepLineOutCurve = Interval(
    0,
    0.5,
    curve: AppCurves.easeInCubic,
  );
  static const Curve stepLineInCurve = Interval(
    0.5,
    1,
    curve: AppCurves.easeOutCubic,
  );

  /// 切換深淺或風格時新配色從觸發點暈開（`ThemeRevealScope`）。比 [spring]
  /// 長一點：圓要從一點擴到螢幕最遠的角，400ms 以內在大螢幕上顯得急；超過
  /// 500ms 則換色後要等太久才看得到全貌。前後放緩，起點與收尾都不突兀。
  static const Duration themeReveal = Duration(milliseconds: 450);
  static const Curve themeRevealCurve = AppCurves.easeInOutCubic;

  /// 點下去之後，蓋圖最多整張蓋多久圓就要開始暈開。再久看起來像沒點到。從
  /// 換色的第一格算起，點下去到那一格還有不到一格，加起來約 100ms。
  static const Duration themeCoverAtMost = Duration(milliseconds: 90);

  /// 都換完色後，蓋圖最多再為看得到的重工作（`RecolorWork`）留幾格。
  static const int themeCoverLinger = 4;

  /// 讀過的地圖從正文縮到整本書：倍率差幾十倍，每一步縮放同樣多，比
  /// [themeReveal] 再長一點才看得出落在哪裡。
  static const Duration bookMapOpen = Duration(milliseconds: 480);

  /// 讀過的地圖放大回正文（返回、點一處）：比 [bookMapOpen] 短，到了才開始
  /// 載入，早到早看到字。
  static const Duration bookMapLand = Duration(milliseconds: 440);

  /// 地圖從靜止出發（點一處、從選單打開）：先慢後穩，看得出要往哪裡去。
  static const Curve bookMapCurve = AppCubic(0.42, 0, 0.14, 1);

  /// 手指還在動就放開：地圖接著那個速度停下來。[speed] 是每秒走完全程的幾倍。
  static Curve bookMapSettleCurve(Duration duration, {required double speed}) =>
      SettleCurve(
        stiffness: 8.2,
        speed: speed * duration.inMicroseconds / Duration.microsecondsPerSecond,
      );

  /// 拖著地圖放手後順勢滑一小段：滑到放手的速度再走 [bookMapGlideReach] 那麼
  /// 遠的地方，後半段慢慢停穩，所以比 [bookMapOpen] 長。
  static const Duration bookMapGlide = Duration(milliseconds: 910);
  static final Duration bookMapGlideReach = bookMapGlide ~/ 7;
  static const Curve bookMapGlideCurve = SettleCurve(stiffness: 7, speed: 7);

  // ─── 面板 ───────────────────────────────────────────────────────────

  /// 選單、面板、小元件滑入或放大。
  static const Duration menu = Duration(milliseconds: 200);
  static const Curve menuCurve = AppCurves.easeOutCubic;

  /// 收起、退場的加速曲線（Material 動態「離場比進場快」）：分頁列、迷你鈕、
  /// 閱讀按鈕與多選工具列滑出時用；[exitReverseCurve] 給「收起就是控制器倒著
  /// 播」的元件當 `reverseCurve`。
  static const Curve exitCurve = AppCurves.easeInCubic;
  static final Curve exitReverseCurve = exitCurve.flipped;

  /// 玻璃彈出選單與章名泡泡收起：和其他收起（[readerMenuOut]、[sheetOut]）
  /// 一樣 0.2 秒（ADR 0095）。選了項目後，畫面要等它收完才做會重建內容的工作，
  /// 工作不疊在收起動畫上（ADR 0037 策略一）。
  static const Duration glassMenuExit = Duration(milliseconds: 200);

  /// 閱讀選單（上、下、亮度條）進場：只滑入，比 [menu] 長，蓋在正文上的大塊
  /// 選單看得出從邊緣進來；收起比進場短、改用加速曲線。亮度條晚
  /// [readerMenuStagger] 出發，三塊錯開。
  static const Duration readerMenuIn = Duration(milliseconds: 320);
  static const Duration readerMenuOut = Duration(milliseconds: 200);
  static const Duration readerMenuStagger = Duration(milliseconds: 60);

  /// 閱讀選單進場的曲線：晚 [delay]（[readerMenuStagger] 或 0）出發的那塊，
  /// 控制器前段 [delay] 不動，之後照 [menuCurve] 滑入。控制器總長是
  /// [readerMenuIn] + [delay]。
  static Curve readerMenuInCurve(Duration delay) => Interval(
    delay.inMicroseconds / (readerMenuIn + delay).inMicroseconds,
    1,
    curve: menuCurve,
  );

  /// 底部面板（`pushAppSheet`，含動作表、閱讀器的外觀與排版／朗讀／替換規則面板、
  /// 有聲書定時面板）：開比閱讀選單收起 [readerMenuOut] 長，滑到位時選單已收完、
  /// 畫面靜止，才在骨架底下建內容；兩者同時結束，建內容那一幀會落在選單收起的
  /// 最後一幀，動畫中單幀重建超過 CI 的工作量上限（ADR 0095）。數字與曲線
  /// 同 Flutter 預設。
  static const Duration sheetIn = Duration(milliseconds: 250);
  static const Duration sheetOut = Duration(milliseconds: 200);
  static const Curve sheetCurve = AppCurves.legacyDecelerate;

  /// 選字選單展開（工具列寬度變化）：比 [menu] 短，改成 [menu] 會變慢；曲線同
  /// [menuCurve]（ADR 0095）。
  static const Duration selectionMenuExpand = Duration(milliseconds: 140);

  /// 加書籤：正文旁的短線長出來、那一句亮一下再退掉。按下時閱讀選單正往外
  /// 收、亮度條還蓋著短線的位置，前 [readerMenuOut] 先不動；短線長 [spring]，
  /// 底色 240ms 亮起、560ms 退掉，播完剛好是 0。刪書籤時短線縮回去用 [menu]。
  static const Duration bookmarkArrive = Duration(milliseconds: 1000);
  static final Curve bookmarkGrowCurve = Interval(
    readerMenuOut.inMicroseconds / bookmarkArrive.inMicroseconds,
    (readerMenuOut + spring).inMicroseconds / bookmarkArrive.inMicroseconds,
    curve: menuCurve,
  );
  static final Curve bookmarkGlowInCurve = Interval(
    readerMenuOut.inMicroseconds / bookmarkArrive.inMicroseconds,
    0.44,
    curve: fadeCurve,
  );
  static const Curve bookmarkGlowOutCurve = Interval(0.44, 1, curve: fadeCurve);

  /// 目錄面板（`ReaderSidePanel`）收放的基準時間，照 Flutter 抽屜的
  /// `_kBaseSettleDuration`，用彈簧收放（沒有曲線）。
  static const Duration sidePanelSettle = Duration(milliseconds: 246);

  // ─── 捲動 ───────────────────────────────────────────────────────────

  /// 程式自己捲到某處（不是接手指速度的甩動）的時長與曲線：書籍詳情捲到目錄與
  /// 定位目前章、發現展開書源、分組列捲到選中項、漫畫上下一屏、書源除錯捲到底，
  /// 統一 0.4 秒（ADR 0095）。
  static const Duration scroll = Duration(milliseconds: 400);
  static const Curve scrollCurve = AppCurves.easeOutCubic;

  /// 閱讀器翻頁速度「標準」的時長；「快」「慢」是讀者選項，留在
  /// `reader_page_turn_speed.dart`。
  static const Duration readerPageTurnNormal = Duration(milliseconds: 260);

  /// 閱讀器翻頁的曲線（讀者選的翻頁速度不改曲線）。
  static const Curve readerPageTurnCurve = AppCurves.easeOutCubic;

  /// 閱讀器把某個字或選取範圍捲進可見區：自己一格，和 [scroll] 分開；數字與
  /// 曲線同翻頁速度「標準」。
  static const Duration readerLocate = readerPageTurnNormal;
  static const Curve readerLocateCurve = readerPageTurnCurve;

  // ─── 按下回饋 ───────────────────────────────────────────────────────

  /// 玻璃按鈕按下縮小的時長與曲線；放開的回彈用 [spring] + [springCurve]。
  static const Duration pressDown = Duration(milliseconds: 90);
  static const Curve pressDownCurve = AppCurves.easeOut;

  /// 列按下的淡墨（`PressInk`）淡掉的時長。
  static const Duration inkFade = Duration(milliseconds: 200);
}

/// 以臨界阻尼附近的彈簧模擬產生的曲線；用於 [AnimationController] 等只接受
/// [Curve] 的位置，讓位移帶一點自然的收尾回彈。
class AppSpringCurve extends Curve {
  const AppSpringCurve({this.bounce = 0.12});

  /// 0 為無回彈；Telegram 的選取指示大約有輕微回彈。
  final double bounce;

  /// 彈簧的快慢，以整段時長為單位。
  static const double omega = 9.0;

  @override
  double transformInternal(double t) {
    // 阻尼振盪：x(t) = 1 - e^(-ζωt) * (cos(ωd t) + ζω/ωd sin(ωd t))
    final zeta = 1.0 - bounce;
    final omegaD = omega * math.sqrt(1 - zeta * zeta + 1e-9);
    final decay = math.exp(-zeta * omega * t);
    final value =
        1 -
        decay *
            (math.cos(omegaD * t) +
                (zeta * omega / omegaD) * math.sin(omegaD * t));
    // 在 t = 1 精確收斂到 1。
    final end =
        1 -
        math.exp(-zeta * omega) *
            (math.cos(omegaD) + (zeta * omega / omegaD) * math.sin(omegaD));
    return value / end;
  }
}

/// 接著原本的速度出發、不過頭地停下來（臨界阻尼的彈簧），在時長結束時剛好
/// 到位。放手後要接手指速度的動畫用。
@immutable
class SettleCurve extends Curve {
  const SettleCurve({required this.stiffness, required this.speed});

  /// 多快停下來，以整段時長為單位：7 時走完一半時長只剩不到一成五的路。
  final double stiffness;

  /// 出發的速度，以整段時長走完全程為 1；超過 [stiffness] 就會衝過頭，照
  /// [stiffness] 算，反方向的當作靜止。
  final double speed;

  double _left(double t) =>
      (1 + (stiffness - speed.clamp(0.0, stiffness)) * t) *
      math.exp(-stiffness * t);

  // 時長結束時還剩的一點點路攤進後半段，最後一格才剛好到位。
  @override
  double transformInternal(double t) => 1 - _left(t) + _left(1) * t * t;

  @override
  bool operator ==(Object other) =>
      other is SettleCurve &&
      other.stiffness == stiffness &&
      other.speed == speed;

  @override
  int get hashCode => Object.hash(stiffness, speed);
}

/// 全 App 的三次貝茲曲線：和 Flutter 同名曲線是同一條，求值改用 [AppCubic]。
/// 新動畫要用 `Curves`、`Easing` 裡的三次貝茲曲線時，從這裡取。
abstract final class AppCurves {
  static const Curve easeInOut = AppCubic(0.42, 0, 0.58, 1);
  static const Curve easeOut = AppCubic(0, 0, 0.58, 1);
  static const Curve easeOutCubic = AppCubic(0.215, 0.61, 0.355, 1);
  static const Curve easeInCubic = AppCubic(0.55, 0.055, 0.675, 0.19);
  static const Curve easeInOutCubic = AppCubic(0.645, 0.045, 0.355, 1);
  static const Curve fastOutSlowIn = AppCubic(0.4, 0, 0.2, 1);
  static const Curve legacyDecelerate = AppCubic(0, 0, 0.2, 1);
  static const Curve legacyAccelerate = AppCubic(0.4, 0, 1, 1);
  static const Curve emphasizedDecelerate = AppCubic(0.05, 0.7, 0.1, 1);
  static const Curve easeInOutCubicEmphasized = AppThreePointCubic(
    Offset(0.05, 0),
    Offset(0.133333, 0.06),
    Offset(0.166666, 0.4),
    Offset(0.208333, 0.82),
    Offset(0.25, 1),
  );
}

/// 三次貝茲曲線，解到浮點精度。
///
/// 和 Flutter 的 [Cubic] 是同一條曲線，只差在求值：[Cubic] 對時間二分到
/// 誤差小於 0.001 就停，取到的點忽前忽後，整頁的位移每一點最多偏一兩個
/// 像素，120Hz 時相鄰兩幀的步幅差到一成，減速曲線中途忽快忽慢
/// 這裡固定二分
/// [_steps] 次、解到浮點精度；步數固定，輸入越大結果一定不會變小。
@immutable
class AppCubic extends Curve {
  const AppCubic(this.a, this.b, this.c, this.d);

  final double a;
  final double b;
  final double c;
  final double d;

  static const int _steps = 52;

  static double _at(double p1, double p2, double m) =>
      ((1 - 3 * p2 + 3 * p1) * m + (3 * p2 - 6 * p1)) * m * m + 3 * p1 * m;

  /// x(m) = [t] 的參數 m。
  double _solve(double t) {
    var lo = 0.0, hi = 1.0;
    for (var i = 0; i < _steps; i++) {
      final m = (lo + hi) / 2;
      if (_at(a, c, m) < t) {
        lo = m;
      } else {
        hi = m;
      }
    }
    return (lo + hi) / 2;
  }

  @override
  double transformInternal(double t) => _at(b, d, _solve(t));

  @override
  bool operator ==(Object other) =>
      other is AppCubic &&
      other.a == a &&
      other.b == b &&
      other.c == c &&
      other.d == d;

  @override
  int get hashCode => Object.hash(a, b, c, d);

  @override
  String toString() => 'AppCubic($a, $b, $c, $d)';
}

/// 兩段 [AppCubic] 在 [midpoint] 接起來（同 Flutter 的 [ThreePointCubic]，
/// 每一段解到浮點精度）。
@immutable
class AppThreePointCubic extends Curve {
  const AppThreePointCubic(this.a1, this.b1, this.midpoint, this.a2, this.b2);

  final Offset a1;
  final Offset b1;
  final Offset midpoint;
  final Offset a2;
  final Offset b2;

  @override
  double transformInternal(double t) {
    final first = t < midpoint.dx;
    final scaleX = first ? midpoint.dx : 1 - midpoint.dx;
    final scaleY = first ? midpoint.dy : 1 - midpoint.dy;
    if (first) {
      return AppCubic(
            a1.dx / scaleX,
            a1.dy / scaleY,
            b1.dx / scaleX,
            b1.dy / scaleY,
          ).transform(t / scaleX) *
          scaleY;
    }
    return AppCubic(
              (a2.dx - midpoint.dx) / scaleX,
              (a2.dy - midpoint.dy) / scaleY,
              (b2.dx - midpoint.dx) / scaleX,
              (b2.dy - midpoint.dy) / scaleY,
            ).transform((t - midpoint.dx) / scaleX) *
            scaleY +
        midpoint.dy;
  }
}

/// 閱讀器開書與跳章的做法（[AppMotion.readerOpening]）。字一律由左而右換場
/// （[AppMotion.skeletonReveal]），不在這裡選。
@immutable
class ReaderOpening {
  const ReaderOpening({
    required this.prefetchOnTap,
    required this.loadingFillsFrame,
    required this.veil,
    required this.framesBeforeReveal,
  });

  /// 點下去就開始讀正文（資料庫、下載、轉換都不在主執行緒）；false 時等換頁
  /// 播完（跳章等紙蓋滿）才開始。排版與建正文一律等換頁播完、紙蓋滿。
  final bool prefetchOnTap;

  /// 載入時排版每幀用掉這一幀剩下的時間；false 時和甩動捲動一樣每幀最多
  /// 4ms（`BudgetGovernor`）。
  final bool loadingFillsFrame;

  /// 紙上骨架怎麼出現、等字時呼不呼吸。正文區的骨架只在記得那一頁的樣子
  /// 時畫（`ReaderSkeletonPageStore`），其他時候只有紙，骨架只在頁首頁尾。
  final VeilRhythm veil;

  /// 正文在紙底下建好、畫出後再隔幾幀掀紙。
  final int framesBeforeReveal;
}

/// 載入時那張紙上的骨架（`LoadingVeilController`）。
@immutable
class VeilRhythm {
  const VeilRhythm({required this.skeletonGrows, required this.breathes});

  /// 骨架照骨架換場由左長出；false 時一出現就畫好。
  final bool skeletonGrows;

  /// 骨架長好、內容還沒好時，停 [AppMotion.readerVeilRest] 後開始呼吸；false
  /// 時骨架靜止到內容好。
  final bool breathes;
}
