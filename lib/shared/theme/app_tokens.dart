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
  static const Color paper200 = Color(0xFFF4EFE3);
  static const Color paper300 = Color(0xFFECE5D4);
  static const Color paper400 = Color(0xFFDCD2BD);

  // Ink (Dark mode surfaces & text)
  static const Color ink50 = Color(0xFFF4EDD7);
  static const Color ink100 = Color(0xFFC8C0AC);
  static const Color ink200 = Color(0xFF8A8473);
  static const Color ink300 = Color(0xFF5F5A4D);
  static const Color ink400 = Color(0xFF3D392F);
  static const Color ink500 = Color(0xFF2A271E);
  static const Color ink600 = Color(0xFF1A1612);
  static const Color ink700 = Color(0xFF100D0A);
  static const Color ink900 = Color(0xFF060403);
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

/// 不能按的鈕、選單項目與清單列（DESIGN.md 原則 5「選單只有一種樣子」）：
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
  const DisabledDim({super.key, this.disabled = true, required this.child});

  final bool disabled;
  final Widget child;

  /// [context] 是否在已經灰掉的 [DisabledDim] 裡。
  static bool covers(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DisabledDimScope>()?.dimmed ??
      false;

  @override
  Widget build(BuildContext context) {
    final dimmed = disabled || covers(context);
    return Opacity(
      opacity: disabled ? AppDisabled.opacity : 1,
      child: _DisabledDimScope(dimmed: dimmed, child: child),
    );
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
  static const BorderRadius topSheetLg = BorderRadius.vertical(
    top: Radius.circular(lg),
  );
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

  /// 單行列最小高度（iOS 觸控目標）。
  static const double rowMinHeight = 44.0;

  /// 帶副標的列最小高度。
  static const double rowTallMinHeight = 60.0;

  /// 分組之間的垂直間距，也是捲到底時最後一組到底部的距離；和頁首的
  /// [AppGlass.headerGap] 同一段，一頁只有一種間距（docs/design/appearance.md
  /// 「間距與圓角」）。
  static const double sectionGap = AppGlass.headerGap;

  /// 分組卡片圓角。
  static const double radius = AppRadius.lg;
  static const BorderRadius cardRadius = AppRadius.cardLg;

  /// 列首上色圖示方塊。
  static const double iconTile = 29.0;
  static const double iconTileRadius = 7.0;
  static const double iconGap = 14.0;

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

  /// 導航頁首的節奏（docs/design/components.md「導航頁首」）：圓鈕到狀態列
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
}

/// 動態參數。
class AppMotion {
  AppMotion._();

  /// 淡入淡出（Telegram 0.25s easeInOut）。
  static const Duration fade = Duration(milliseconds: 250);
  static const Curve fadeCurve = Curves.easeInOut;

  /// 換場前最多等封面解碼多久（`CoverWait.brief`：發現的書單等頁面）。等待時
  /// 骨架照常呼吸；再久就寧可讓還沒好的封面晚點各自淡入，不讓整頁卡在
  /// 骨架。開 App 的書架不設上限（ADR 0031）。
  static const Duration revealCoverWait = Duration(milliseconds: 300);

  /// 選單、面板滑入。
  static const Duration menu = Duration(milliseconds: 200);
  static const Curve menuCurve = Curves.easeOutCubic;

  /// 閱讀選單（上、下、亮度條）進場：只滑入，比 [menu] 長，蓋在正文
  /// 上的大塊選單看得出從邊緣進來；收起比進場短、改用加速曲線（Material
  /// 動態「離場比進場快」）。亮度條晚 [readerMenuStagger] 出發，三塊錯開。
  static const Duration readerMenuIn = Duration(milliseconds: 320);
  static const Duration readerMenuOut = Duration(milliseconds: 200);
  static const Duration readerMenuStagger = Duration(milliseconds: 60);

  /// 程式自己捲到某處（不是接手指速度的甩動）的時長與曲線，取自閱讀器的字
  /// 定位與翻頁速度「標準」。
  static const Duration scroll = Duration(milliseconds: 260);
  static const Curve scrollCurve = Curves.easeOutCubic;

  /// 分頁選取指示、按壓回彈等彈簧動畫（Telegram spring 0.4s）。
  static const Duration spring = Duration(milliseconds: 400);
  static const Curve springCurve = AppSpringCurve();

  /// 頁首字樣的淡墨流光掃過一次。標題只有兩個字，掃太快像在閃爍警示；
  /// 1.6 秒約是 [fade] 的六倍，看得出在動又不搶眼。
  static const Duration sheen = Duration(milliseconds: 1600);

  /// 切換深淺或風格時新配色從觸發點暈開（`ThemeRevealScope`）。比 [spring]
  /// 長一點：圓要從一點擴到螢幕最遠的角，400ms 以內在大螢幕上顯得急；超過
  /// 500ms 則換色後要等太久才看得到全貌。前後放緩，起點與收尾都不突兀。
  static const Duration themeReveal = Duration(milliseconds: 450);
  static const Curve themeRevealCurve = Curves.easeInOutCubic;

  /// 骨架載入的呼吸脈動：一次由深到淺（往返一輪 1.6 秒）。比 [fade] 慢
  /// 六倍以上，讀起來是安靜的等待，不像閃爍。
  static const Duration skeletonPulse = Duration(milliseconds: 800);

  /// 預留停頓：主執行緒的一段重工作在靜止的畫面上做完後，隔這麼久才播下一段
  /// 動畫，動畫的每一幀都不和工作擠在一起（ADR 0036 第 2 條、ADR 0037 策略一）。
  static const Duration stillGap = Duration(milliseconds: 100);
}

/// 以臨界阻尼附近的彈簧模擬產生的曲線；用於 [AnimationController] 等只接受
/// [Curve] 的位置，讓位移帶一點自然的收尾回彈。
class AppSpringCurve extends Curve {
  const AppSpringCurve({this.bounce = 0.12});

  /// 0 為無回彈；Telegram 的選取指示大約有輕微回彈。
  final double bounce;

  @override
  double transformInternal(double t) {
    // 阻尼振盪：x(t) = 1 - e^(-ζωt) * (cos(ωd t) + ζω/ωd sin(ωd t))
    const omega = 9.0;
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
