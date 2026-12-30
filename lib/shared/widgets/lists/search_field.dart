import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../fade_switch.dart';
import '../glass/glass.dart';
import '../hit_slop.dart';
import '../skeleton/grouped_list_skeleton.dart';
import '../text/ui_text.dart';

/// 搜尋框右端的小膠囊（搜尋頁的類別與範圍）。
class SearchFieldCapsule {
  const SearchFieldCapsule({required this.widthOf, required this.builder});

  /// 完整的膠囊多寬，用來判斷字放不放得下。
  final double Function(BuildContext context) widthOf;

  /// [compact] 時字放不下，收成一顆 [GlassCapsule.height] 寬的圓。
  final Widget Function(BuildContext context, {required bool compact}) builder;
}

/// Telegram 式圓角搜尋框：左側放大鏡、有字時右側出現清除鈕。
///
/// 預設為淡墨填色底（放在面板、頁首玻璃上）；浮在捲動內容上方時傳
/// `glass: true` 改用玻璃底。放在頁首標題的位置（`GlassNavHeader.search`）時
/// 高度由頁首給。
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.controller,
    this.hintText = '搜尋',
    this.shortHintText,
    this.translateHint = true,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.textInputAction = TextInputAction.search,
    this.glass = false,
    this.enabled = true,
    this.onStop,
    this.capsule,
  }) : assert(capsule == null || focusNode != null);

  static const double height = 36.0;

  static final TextStyle _textStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.25,
  );

  /// 實際多高：字放大到放不進 [height] 時跟著長高。放在固定高度的地方時照
  /// 這個高度留位置。
  static double heightOf(BuildContext context) =>
      math.max(height, AppTextStyles.lineHeightOf(context, _textStyle));

  static const double _iconSize = 19;
  static const EdgeInsets _iconPadding = EdgeInsets.only(
    left: AppSpacing.md,
    right: AppSpacing.xs,
  );

  /// 輸入框在圖示與字之間自己還留一點。
  static const double _textInset = 6;

  static double _widthOf(BuildContext context, String text, TextStyle style) =>
      GroupedItemShape.textSize(
        context,
        text,
        // [TextField] 的字接在 `bodyLarge` 上，字距照它；少算的話最後一個字
        // 放不下。
        style: Theme.of(context).textTheme.bodyLarge!.merge(style),
        maxWidth: double.infinity,
        maxLines: 1,
      ).width;

  /// 提示字縮到這個比例還放不下，就換成 [shortHintText]。系統字級放得再大，
  /// 提示字最小也是一般字級的這個比例，再放不下就收在「…」。
  static const double _hintMinScale = 0.75;

  /// 提示字只有一行、不能拖：字放大到放不下 [width] 時縮到剛好放得下。
  (String, TextStyle) _fitHint(
    BuildContext context,
    TextStyle style,
    double width,
  ) {
    final room = width - _iconPadding.horizontal - _iconSize - _textInset;
    final hint = _hintOf(context, hintText);
    if (room <= 0) return (hint, style);
    var text = hint;
    var needed = _widthOf(context, text, style);
    if (shortHintText != null && needed * _hintMinScale > room) {
      text = _hintOf(context, shortHintText!);
      needed = _widthOf(context, text, style);
    }
    var fitted = style;
    // 字距不跟著字級縮，只照比例算會差一點點、最後一個字變成「…」：量了再縮。
    for (var i = 0; i < 4 && needed > room; i++) {
      fitted = fitted.copyWith(fontSize: fitted.fontSize! * room / needed);
      needed = _widthOf(context, text, fitted);
    }
    final smallest =
        _textStyle.fontSize! *
        _hintMinScale /
        MediaQuery.textScalerOf(context).scale(1);
    if (fitted.fontSize! < math.min(smallest, style.fontSize!)) {
      fitted = fitted.copyWith(fontSize: smallest);
    }
    return (text, fitted);
  }

  /// 縮小的提示字和輸入的字對齊的是基線，字小的看起來偏低：往上移這麼多，
  /// 字墨才和放大鏡、輸入的字同一個中心。不到 1 看不出來，不移。
  static double _hintRise(
    BuildContext context,
    TextStyle style,
    TextStyle hintStyle,
  ) {
    final rise =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) *
        (1 - hintStyle.fontSize! / style.fontSize!) *
        RenderInkCentered.inkCenter;
    return rise < 1 ? 0 : rise;
  }

  String _hintOf(BuildContext context, String hint) =>
      translateHint ? UiLanguageText.convert(context, hint) : hint;

  final TextEditingController controller;
  final String hintText;

  /// [hintText] 放不下時改寫這一句（帶著的名稱太長、窄手機上旁邊有小膠囊）。
  final String? shortHintText;

  /// 提示字裡有分組名稱這類資料時給 false，不跟介面語言轉換（ADR 0066）。
  final bool translateHint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final TextInputAction textInputAction;

  /// 以玻璃膠囊取代填色底。
  final bool glass;

  /// 停用時變淡、不能輸入（例如還沒有書源可搜，ADR 0059）。
  final bool enabled;

  /// 正在搜尋、按了就結束：不是 null 時清除鈕的位置換成紅色的「結束」，兩顆
  /// 一樣大，原地淡換。
  final VoidCallback? onStop;

  /// 框右端的小膠囊；要給 [focusNode]。
  final SearchFieldCapsule? capsule;

  /// 清除鈕、結束鈕那一格的寬度。
  static const double _actionWidth = 36;

  /// 小膠囊到框邊，上下與右邊一樣。
  static const double _capsuleInset =
      (AppGlass.buttonSize - GlassCapsule.height) / 2;

  /// 旁邊放完整的膠囊時，框裡的字（還沒打字時是短的提示字）放不放得下。
  bool _fitsBesideCapsule(BuildContext context, TextStyle style, double width) {
    final text = controller.text;
    final room =
        width -
        _iconPadding.horizontal -
        _iconSize -
        _textInset -
        (text.isEmpty && onStop == null ? 0 : _actionWidth) -
        capsule!.widthOf(context) -
        _capsuleInset;
    final shown = text.isEmpty
        ? _hintOf(context, shortHintText ?? hintText)
        : text;
    return _widthOf(context, shown, style) <= room;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final muted = chrome.sectionText;
    // 放在 44 高的頁首裡時字收緊行高，不被裁掉。
    final textStyle = AppTextStyles.fitLine(
      context,
      _textStyle,
      height: AppGlass.buttonSize,
    );
    final content = Row(
      children: [
        Expanded(
          // 輸入區撐滿整個膠囊高度、放大鏡放在前綴：點膠囊任何地方（清除鈕
          // 以外）都會聚焦，不只中間一條字高。
          child: LayoutBuilder(
            builder: (context, box) {
              final (hint, hintStyle) = _fitHint(
                context,
                textStyle,
                box.maxWidth,
              );
              final line = AppTextStyles.lineHeightOf(context, textStyle);
              final rise = _hintRise(context, textStyle, hintStyle);
              final hintLook = hintStyle.copyWith(
                color: muted.withValues(alpha: 0.8),
              );
              return _RewindOnBlur(
                builder: (scroll) => TextField(
                  scrollController: scroll,
                  controller: controller,
                  focusNode: focusNode,
                  enabled: enabled,
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                  textInputAction: textInputAction,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  style: textStyle.copyWith(color: scheme.onSurface),
                  decoration: InputDecoration(
                    isCollapsed: true,
                    // 只有一行、字長了往左捲；上下補到撐滿整個膠囊。
                    contentPadding: EdgeInsets.symmetric(
                      vertical: math.max(0, (box.maxHeight - line) / 2),
                    ),
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    prefixIcon: Padding(
                      padding: _iconPadding,
                      child: Icon(
                        Icons.search_rounded,
                        size: _iconSize,
                        color: muted,
                      ),
                    ),
                    prefixIconConstraints: const BoxConstraints(),
                    hintText: rise == 0 ? hint : null,
                    hintStyle: hintLook,
                    hint: rise == 0
                        ? null
                        : Transform.translate(
                            offset: Offset(0, -rise),
                            child: Text(
                              hint,
                              style: Theme.of(context).textTheme.bodyLarge!
                                  .merge(hintLook),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                  ),
                ),
              );
            },
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            final stopping = onStop != null;
            if (value.text.isEmpty && !stopping) {
              return SizedBox(
                width: capsule == null ? AppSpacing.md : AppSpacing.xs,
              );
            }
            final label = UiLanguageText.convert(
              context,
              stopping ? '結束搜尋' : '清除',
            );
            // 圖示那一格 36 見方，寬度往字的那一側補到 44；字放大後框比它高，
            // 上下也補。
            return HitSlop(
              minSize: const Size(0, AppGlass.buttonSize),
              // 右邊那一截讓給小膠囊時，左邊多補一樣多。
              inflate: EdgeInsets.only(
                left:
                    AppGlass.buttonSize -
                    _actionWidth +
                    (capsule == null ? 0 : _capsuleInset),
              ),
              child: Semantics(
                button: true,
                label: label,
                child: Tooltip(
                  message: label,
                  excludeFromSemantics: true,
                  child: PressScale(
                    onTap:
                        onStop ??
                        () {
                          controller.clear();
                          onChanged?.call('');
                        },
                    child: SizedBox.square(
                      dimension: _actionWidth,
                      child: SwapSwitcher(
                        value: stopping,
                        decorative: true,
                        child: SizedBox.square(
                          dimension: _actionWidth,
                          child: Icon(
                            stopping
                                ? Icons.stop_circle_rounded
                                : Icons.cancel_rounded,
                            size: stopping ? 20 : 17,
                            color: stopping ? scheme.error : muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
    final field = DisabledDim(
      disabled: !enabled,
      // 清除鈕也屬於搜尋框，清空後可以直接接著打字。
      child: TextFieldTapRegion(child: content),
    );
    final trailing = capsule;
    final row = trailing == null
        ? field
        : LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                Expanded(child: field),
                // 點擊範圍上下撐滿框、右邊到框邊；收成圓的時左邊再補到 44。也算在
                // 搜尋框裡：手指一放上去就收鍵盤的話，膠囊會在按著的時候變寬。
                HitSlop(
                  inflate: const EdgeInsets.fromLTRB(
                    AppGlass.buttonSize - GlassCapsule.height - _capsuleInset,
                    0,
                    _capsuleInset,
                    0,
                  ),
                  minSize: const Size(0, AppGlass.buttonSize),
                  child: TextFieldTapRegion(
                    child: _CapsuleSlot(
                      field: this,
                      textStyle: textStyle,
                      width: box.maxWidth,
                    ),
                  ),
                ),
                const SizedBox(width: _capsuleInset),
              ],
            ),
          );
    // 框高 36，可點的範圍上下各補到 44。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: SizedBox(
        height: heightOf(context),
        child: glass
            ? GlassSurface(borderRadius: AppRadius.pillShape, child: row)
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(
                    alpha: Theme.of(context).brightness == Brightness.dark
                        ? 0.1
                        : 0.07,
                  ),
                  borderRadius: AppRadius.pillShape,
                ),
                child: row,
              ),
      ),
    );
  }
}

/// 離開輸入時把字捲回開頭：打完一長串送出後停在字尾，看不到搜的是什麼。
/// 再點進去，游標與捲動照系統的行為。
class _RewindOnBlur extends StatefulWidget {
  const _RewindOnBlur({required this.builder});

  final Widget Function(ScrollController scroll) builder;

  @override
  State<_RewindOnBlur> createState() => _RewindOnBlurState();
}

class _RewindOnBlurState extends State<_RewindOnBlur> {
  final _scroll = ScrollController();
  bool _focused = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onFocusChange(bool focused) {
    _focused = focused;
    if (focused) return;
    // 輸入法選字和送出常落在同一格，那時系統的「捲到游標」還排在這一格之後，
    // 要等它跑過再捲。
    WidgetsBinding.instance.addPostFrameCallback((_) => _rewind());
  }

  void _rewind() {
    if (!mounted || _focused || !_scroll.hasClients) return;
    final position = _scroll.position;
    // 輸入框一律由左往右捲，由右往左排的字開頭在另一端。
    _scroll.jumpTo(
      Directionality.of(context) == TextDirection.ltr
          ? position.minScrollExtent
          : position.maxScrollExtent,
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: _onFocusChange,
    child: widget.builder(_scroll),
  );
}

/// 小膠囊那一格，記得膠囊現在是不是收成圖示：打的字比類別重要，放不下就收，
/// 送出後也一樣。收起後在輸入中一直維持圖示，組字時字數忽長忽短不會跟著伸縮；
/// 清空，或離開輸入而且整串放得下時才展開。
class _CapsuleSlot extends StatefulWidget {
  const _CapsuleSlot({
    required this.field,
    required this.textStyle,
    required this.width,
  });

  final SearchField field;
  final TextStyle textStyle;
  final double width;

  @override
  State<_CapsuleSlot> createState() => _CapsuleSlotState();
}

class _CapsuleSlotState extends State<_CapsuleSlot> {
  bool _compact = false;

  @override
  Widget build(BuildContext context) {
    final field = widget.field;
    return ListenableBuilder(
      listenable: Listenable.merge([field.controller, field.focusNode]),
      builder: (context, _) {
        final typing =
            field.focusNode!.hasFocus && field.controller.text.isNotEmpty;
        _compact =
            (_compact && typing) ||
            !field._fitsBesideCapsule(context, widget.textStyle, widget.width);
        return field.capsule!.builder(context, compact: _compact);
      },
    );
  }
}
