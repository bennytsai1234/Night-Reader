import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:flutter/services.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../../theme/context_ext.dart';
import '../text/clause_text.dart';
import '../text/filled_text_builder.dart';
import '../glass/glass.dart';
import '../hit_slop.dart';
import 'popup_routes.dart';
import '../lists/grouped_list.dart';

import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

/// 提示框的一個按鈕。每顆按鈕一樣的字級、字重與強調色，刪除這類危險動作
/// 也不換色：後果寫在說明（[showAppAlert] 的 `irreversible`）。
class AppAlertAction<T> {
  const AppAlertAction({
    required this.label,
    required this.value,
    this.enabled = true,
  });

  final String label;
  final T value;
  final bool enabled;
}

/// Telegram 式置中提示框：標題、說明、可選的自訂內容，按鈕以髮絲線分隔。
/// 按鈕是左邊「取消」、右邊要做的動作兩顆；三顆以內橫排，目前寬度與系統
/// 字級下有一顆的字排不下就改成上下排，字不截斷。
///
/// 標題直接問要做什麼（「刪除 3 本書？」），說明只寫一句後果；做了就回
/// 不去的給 [irreversible]，說明下面另起一行危險色的「無法復原」，說明裡
/// 不再寫一次。
///
/// 給了 [backValue] 時，按返回（鍵或手勢）等於按下傳回它的那顆按鈕，例如
/// 按返回跳出的「加入書架？」再按一次返回就是不加入直接離開；點框外照樣
/// 只收起提示框。
Future<T?> showAppAlert<T>({
  required BuildContext context,
  String? title,
  String? message,
  Widget? content,
  required List<AppAlertAction<T>> actions,
  bool irreversible = false,
  bool barrierDismissible = true,
  bool translateTitle = true,
  bool translateMessage = true,
  T? backValue,
}) {
  return _showAlertRoute<T>(
    context: context,
    // 有 [backValue] 時點框外由 [_BackAnswers] 自己收：遮罩的點擊和返回一樣
    // 走 maybePop，分不出是哪一個。
    barrierDismissible: backValue == null && barrierDismissible,
    builder: (context) {
      final alert = AppAlert<T>(
        title: title,
        message: message,
        irreversible: irreversible,
        translateTitle: translateTitle,
        translateMessage: translateMessage,
        content: content,
        actions: actions,
      );
      if (backValue == null) return alert;
      return _BackAnswers<T>(
        value: backValue,
        dismissible: barrierDismissible,
        child: alert,
      );
    },
  );
}

/// 返回鍵或手勢傳回 [value]；點框外（[dismissible] 時）只收起、傳回 null。
class _BackAnswers<T> extends StatelessWidget {
  const _BackAnswers({
    required this.value,
    required this.dismissible,
    required this.child,
  });

  final T value;
  final bool dismissible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope<T>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(value);
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (dismissible)
            Positioned.fill(
              child: Semantics(
                label: UiLanguageText.convert(context, '關閉'),
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

/// 需要自己管理狀態（輸入框、勾選）的置中提示框；外觀與動畫同
/// [showAppAlert]，內容由 [builder] 在 [StatefulBuilder] 內建立。
///
/// 輸入框的控制器由提示框擁有：[fieldTexts] 每一項建立一個控制器，依序傳給
/// [builder]，提示框退場動畫結束、卸載時才釋放。呼叫端不要自行建立並在
/// `await` 之後釋放控制器——Future 在退場動畫開始時就完成，動畫期間輸入框
/// 仍在使用控制器。需要輸入值時在按鈕回呼中讀取，或作為結果 pop 回來。
Future<T?> showStatefulAppAlert<T>({
  required BuildContext context,
  required Widget Function(
    BuildContext context,
    StateSetter setState,
    List<TextEditingController> fields,
  )
  builder,
  List<String> fieldTexts = const [],
  bool barrierDismissible = true,
}) {
  return _showAlertRoute<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (context) => TextControllersScope(
      initialTexts: fieldTexts,
      builder: (context, fields) => StatefulBuilder(
        builder: (context, setState) => builder(context, setState, fields),
      ),
    ),
  );
}

/// 只問一格字的提示框：左「取消」、右 [submitLabel]，單行框按鍵盤的完成鍵
/// 等於按右邊那顆。傳回填的字（去掉前後空白），取消或點框外是 null。
///
/// 框裡沒有字時右邊那顆灰著、完成鍵不送出；空著也有意思的（清空等於刪除、
/// 選填）給 [allowEmpty]。[errorOf] 檢查填的字，格式不對時傳回要寫在框下的
/// 紅字、提示框留著，改了字紅字就收掉。
///
/// 除了輸入框還有別的內容（驗證碼圖片、捷徑）時用 [layout] 排，拿到輸入框與
/// 「照這個字送出」。
Future<String?> showAppPrompt({
  required BuildContext context,
  required String title,
  String initialText = '',
  String submitLabel = '確定',
  String? hintText,
  bool allowEmpty = false,
  String? Function(String text)? errorOf,
  bool autofocus = true,
  int maxLines = 1,
  TextInputType? keyboardType,
  List<TextInputFormatter>? inputFormatters,
  bool barrierDismissible = true,
  Widget Function(Widget field, ValueChanged<String> submit)? layout,
}) {
  ({String text, String error})? rejected;
  return showStatefulAppAlert<String>(
    context: context,
    fieldTexts: [initialText],
    barrierDismissible: barrierDismissible,
    builder: (dialogContext, setState, fields) {
      final field = fields.single;
      void submit() {
        if (!allowEmpty && !field.isFilled) return;
        final text = field.text.trim();
        final error = errorOf?.call(text);
        if (error != null) {
          setState(() => rejected = (text: field.text, error: error));
          return;
        }
        Navigator.of(dialogContext).pop(text);
      }

      return FilledTextBuilder(
        controller: field,
        builder: (context, filled) {
          final input = AlertTextField(
            controller: field,
            autofocus: autofocus,
            hintText: hintText,
            errorText: rejected?.text == field.text ? rejected?.error : null,
            maxLines: maxLines,
            keyboardType: keyboardType,
            inputFormatters: inputFormatters,
            onSubmitted: maxLines == 1 ? (_) => submit() : null,
          );
          return AppAlert<bool>(
            title: title,
            content:
                layout?.call(input, Navigator.of(dialogContext).pop) ?? input,
            actions: [
              const AppAlertAction(label: '取消', value: false),
              AppAlertAction(
                label: submitLabel,
                value: true,
                enabled: allowEmpty || filled,
              ),
            ],
            onAction: (confirmed) =>
                confirmed ? submit() : Navigator.of(dialogContext).pop(),
          );
        },
      );
    },
  );
}

/// 開一個進度框這類要由程式收掉的提示框，外觀與動畫同 [showStatefulAppAlert]；
/// 傳回的 [AppAlertHandle] 只收得掉這一個：同時開著好幾個、上面又疊了別的
/// 畫面時，收「最上面的」會收錯。
AppAlertHandle<T> showClosableAppAlert<T>({
  required BuildContext context,
  required Widget Function(BuildContext context, StateSetter setState) builder,
  bool barrierDismissible = true,
}) {
  final (route, closed) = _pushAlertRoute<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (context) => StatefulBuilder(builder: builder),
  );
  return AppAlertHandle._(route, closed);
}

/// [showClosableAppAlert] 開的提示框。
class AppAlertHandle<T> {
  AppAlertHandle._(this._route, this.closed);

  final Route<T> _route;

  /// 提示框收掉時完成：按了按鈕、按返回鍵、[close]，或被拿掉。
  final Future<T?> closed;

  /// 只收掉這一個：在最上面時照退場動畫收，被別的畫面蓋住時直接拿掉；已經
  /// 收掉的不做事。剛開、還沒畫出第一幀時一樣收得到。
  void close() {
    final navigator = _route.navigator;
    if (navigator == null || !_route.isActive) return;
    if (_route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(_route);
    }
  }
}

Future<T?> _showAlertRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool barrierDismissible,
}) => _pushAlertRoute<T>(
  context: context,
  builder: builder,
  barrierDismissible: barrierDismissible,
).$2;

/// 推出提示框的路由，傳回路由本身與它收掉時完成的 Future。
(Route<T>, Future<T?>) _pushAlertRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool barrierDismissible,
}) {
  final origin = PopupOrigin.of(context);
  final navigator = Navigator.of(origin.context, rootNavigator: true);
  final route = _AlertRoute<T>(
    barrierThemes: InheritedTheme.capture(
      from: origin.context,
      to: navigator.context,
    ),
    barrierDerive: origin.derive,
    barrierDismissible: barrierDismissible,
    barrierLabel: UiLanguageText.convert(context, '關閉'),
    barrierColor: AppChrome.of(context).barrier,
    transitionDuration: AppMotion.menu,
    pageBuilder: (context, _, _) => builder(context),
    // 提示框在原地出現，只淡入不縮放；是玻璃，所以由玻璃自己連同模糊一起
    // 淡（ADR 0022）。
    transitionBuilder: (context, animation, _, child) => GlassReveal(
      animation: CurvedAnimation(parent: animation, curve: AppMotion.fadeCurve),
      child: child,
    ),
  );
  return (route, navigator.push<T>(route));
}

/// 提示框的路由（照 [showGeneralDialog]），遮罩跟著當下主題
/// （[LiveDialogBarrier]）。提示框的內容照 [showGeneralDialog] 不複製打開處
/// 的主題，用 App 的主題。
class _AlertRoute<T> extends RawDialogRoute<T> with LiveDialogBarrier<T> {
  _AlertRoute({
    required this.barrierThemes,
    required this.barrierDerive,
    required super.pageBuilder,
    required super.barrierDismissible,
    required super.barrierLabel,
    required super.barrierColor,
    required super.transitionDuration,
    required super.transitionBuilder,
  });

  @override
  final CapturedThemes barrierThemes;

  @override
  final ThemeDerivation? barrierDerive;
}

/// 擁有一組輸入框控制器：隨此元件建立，在它卸載時才釋放。
///
/// 對話框與底部面板的 Future 在退場動畫開始時就完成，若在那之後釋放控制器，
/// 退場動畫中的輸入框會使用到已釋放的控制器。把控制器交給路由內的這個元件
/// 擁有即可；[showStatefulAppAlert] 已內建，底部面板可直接包在 builder 外層。
class TextControllersScope extends StatefulWidget {
  const TextControllersScope({
    super.key,
    required this.initialTexts,
    required this.builder,
  });

  /// 每一項建立一個控制器，作為初始文字。
  final List<String> initialTexts;
  final Widget Function(
    BuildContext context,
    List<TextEditingController> controllers,
  )
  builder;

  @override
  State<TextControllersScope> createState() => _TextControllersScopeState();
}

class _TextControllersScopeState extends State<TextControllersScope> {
  late final List<TextEditingController> _controllers = [
    for (final text in widget.initialTexts) TextEditingController(text: text),
  ];

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controllers);
}

/// 確認類提示框；按下確認回傳 true，取消或點外面回傳 false。按返回跳出的
/// 「要離開嗎」這類給 [backConfirms]：再按一次返回等於按確認。
Future<bool> showAppConfirm({
  required BuildContext context,
  required String title,
  String? message,
  Widget? content,
  String confirmLabel = '確定',
  String cancelLabel = '取消',
  bool irreversible = false,
  bool translateTitle = true,
  bool translateMessage = true,
  bool backConfirms = false,
}) async {
  final result = await showAppAlert<bool>(
    context: context,
    title: title,
    message: message,
    irreversible: irreversible,
    backValue: backConfirms ? true : null,
    translateTitle: translateTitle,
    translateMessage: translateMessage,
    content: content,
    actions: [
      AppAlertAction(label: cancelLabel, value: false),
      AppAlertAction(label: confirmLabel, value: true),
    ],
  );
  return result ?? false;
}

/// 提示框本體；需要自行管理狀態（例如輸入框）的對話框用
/// [showStatefulAppAlert] 開啟，在其 builder 裡使用。
class AppAlert<T> extends StatelessWidget {
  const AppAlert({
    super.key,
    this.title,
    this.message,
    this.content,
    required this.actions,
    this.onAction,
    this.irreversible = false,
    this.translateTitle = true,
    this.translateMessage = true,
  });

  final String? title;
  final String? message;

  /// 做了就回不去：說明下面另起一行危險色的「無法復原」。
  final bool irreversible;

  /// 標題或說明整段是資料（書源名稱、書源傳來的訊息、網址）時給 false，
  /// 不跟介面語言轉換。句子裡夾著名稱的照介面語言整句轉（ADR 0066）。
  final bool translateTitle;
  final bool translateMessage;
  final Widget? content;
  final List<AppAlertAction<T>> actions;

  /// 覆寫按鈕行為；預設為 `Navigator.pop(value)`。
  final ValueChanged<T>? onAction;

  /// 寬 320：說明是 15 號字，290 時平均多排快半行，三分之一的說明最後
  /// 一行只剩一兩個字（2026-11-18 量 12 則真的說明）。窄手機收到螢幕寬減
  /// 兩側留白。
  static const double _width = 320;

  /// 按鈕字左右各留的空間。
  static const double _labelPadding = AppSpacing.md;

  /// 按鈕字排成一行要多寬：照畫面上的字（介面語言、系統字級與粗體）量。
  static double _labelWidth(
    BuildContext context,
    String label,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: skeletonTextSpan(
        context,
        text: UiLanguageText.convert(context, label),
        style: style,
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final width = painter.maxIntrinsicWidth.ceilToDouble();
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final danger = Theme.of(context).brightness == Brightness.dark
        ? AppPalette.rustDark
        : AppPalette.rust;
    // 提示框裡只有兩種字級：標題與按鈕 17，其餘 15（說明、自訂內容）。
    final bodyStyle = AppTextStyles.bodyBase.copyWith(color: scheme.onSurface);
    final labelStyle = AppTextStyles.bodyMd.copyWith(
      height: 1.2,
      fontWeight: FontWeight.w600,
    );

    Widget actionButton(AppAlertAction<T> action) {
      final button = InkWell(
        onTap: action.enabled
            ? () {
                if (onAction != null) {
                  onAction!(action.value);
                } else {
                  Navigator.of(context).pop(action.value);
                }
              }
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppGrouped.rowMinHeight + AppSpacing.xs,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _labelPadding,
              vertical: AppSpacing.sm,
            ),
            child: Center(
              child: UiText(
                action.label,
                textAlign: TextAlign.center,
                style: labelStyle.copyWith(
                  color: context.actionColor(
                    scheme.primary,
                    enabled: action.enabled,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      // 灰掉的那顆讀屏也要念得出不能按。
      return MergeSemantics(
        child: Semantics(button: true, enabled: action.enabled, child: button),
      );
    }

    final separator = chrome.popupSeparator;

    // 按鈕排得下就橫排，有一顆的字排不下就上下排（照這個寬度與系統字級量）。
    bool fitsInRow(double width) {
      final count = actions.length;
      if (count > 3) return false;
      final room =
          (width - AppGlass.hairline * (count - 1)) / count - _labelPadding * 2;
      return actions.every(
        (action) => _labelWidth(context, action.label, labelStyle) <= room,
      );
    }

    Widget buttons({required bool horizontal}) {
      if (horizontal) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0)
                  Container(width: AppGlass.hairline, color: separator),
                Expanded(child: actionButton(actions[i])),
              ],
            ],
          ),
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) Container(height: AppGlass.hairline, color: separator),
            actionButton(actions[i]),
          ],
        ],
      );
    }

    final contentSlop = content == null
        ? EdgeInsets.zero
        : const EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.sm);
    final body = Padding(
      // 文字區上下一樣，到下面的按鈕分隔線和到頂端同一段。
      padding: const EdgeInsets.all(AppSpacing.xl),
      // 輸入框（40 高）、捷徑膠囊（34 高）在最上或最下時，往上下的空白補
      // 到 44 的點擊範圍。
      child: HitSlop(
        inflate: contentSlop.copyWith(top: 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Semantics(
                header: true,
                child: UiText(
                  title!,
                  translate: translateTitle,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.titleMd.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ),
            if (message != null) ...[
              if (title != null) const SizedBox(height: AppSpacing.sm),
              ClauseText(
                message!,
                translate: translateMessage,
                textAlign: TextAlign.center,
                style: bodyStyle,
              ),
            ],
            if (irreversible) ...[
              if (title != null || message != null)
                const SizedBox(height: AppSpacing.sm),
              _IrreversibleLine(color: danger),
            ],
            if (content != null) ...[
              const SizedBox(height: AppSpacing.md),
              HitSlop(
                inflate: contentSlop,
                child: DefaultTextStyle.merge(
                  style: bodyStyle,
                  child: content!,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    final line = Container(height: AppGlass.hairline, color: separator);

    return Center(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: media.viewInsets.bottom,
          left: AppSpacing.xxl,
          right: AppSpacing.xxl,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: _width,
            maxHeight: math.max(
              0,
              media.size.height -
                  media.viewInsets.bottom -
                  media.padding.vertical -
                  AppSpacing.xxxl * 2,
            ),
          ),
          child: GlassSurface(
            borderRadius: AppRadius.cardXl,
            grouped: false,
            tint: chrome.popupTint(0.94),
            child: Material(
              type: MaterialType.transparency,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 上下排的按鈕可能比鍵盤上方剩的高度還高：連同說明整框一起
                  // 捲，才不會擠掉說明或按鈕。橫排時按鈕固定在底下。
                  if (actions.isNotEmpty && !fitsInRow(constraints.maxWidth)) {
                    return SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [body, line, buttons(horizontal: false)],
                      ),
                    );
                  }
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(child: SingleChildScrollView(child: body)),
                      line,
                      buttons(horizontal: true),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 「無法復原」：說明下面獨立一行，危險色、加粗，讓最重要的後果一眼看到。
class _IrreversibleLine extends StatelessWidget {
  const _IrreversibleLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = AppTextStyles.bodyBase.copyWith(
      color: color,
      fontWeight: FontWeight.w600,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          Icons.error_outline_rounded,
          // 圖示和字一樣大，跟著系統字級放大。
          size: MediaQuery.textScalerOf(context).scale(style.fontSize!),
          color: color,
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(child: UiText('無法復原', style: style)),
      ],
    );
  }
}

/// 提示框內的一張分組卡片（[AppAlert.content]）：幾格輸入框，或一列開關。
/// 要勾好幾項的不放提示框，用底部面板。
class AlertGroupedCard extends StatelessWidget {
  const AlertGroupedCard({super.key, required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: AppRadius.cardMd,
      child: ColoredBox(
        color: AppChrome.of(context).groupedBackground,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const InsetSeparator(indent: AppGrouped.rowPadding),
              rows[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// 提示框內的輸入框：分組底色的圓角欄位，沒有外框線。
class AlertTextField extends StatelessWidget {
  const AlertTextField({
    super.key,
    required this.controller,
    this.hintText,
    this.errorText,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.maxLines = 1,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
  });

  final TextEditingController controller;
  final String? hintText;
  final String? errorText;
  final ValueChanged<String>? onChanged;

  /// 單行框按鍵盤的完成鍵：等於按提示框的預設按鈕，各呼叫處把那顆按鈕的
  /// 做法傳進來。多行框（[maxLines] 不是 1）完成鍵是換行，不傳。
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    const border = OutlineInputBorder(
      borderRadius: AppRadius.cardMd,
      borderSide: BorderSide.none,
    );
    final hintLines = maxLines == 1
        ? AppTextStyles.hintLines(context, 3)
        : null;
    // 框高 40，可點的範圍上下補到 44。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        maxLines: maxLines,
        keyboardType: keyboardType,
        textInputAction: textInputAction,
        inputFormatters: inputFormatters,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        style: AppTextStyles.bodyBase.copyWith(
          height: 1.3,
          color: scheme.onSurface,
        ),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: chrome.groupedBackground,
          hintText: UiLanguageText.convertNullable(context, hintText),
          // 字放大到一行放不下時換行，框跟著長高。
          hintMaxLines: hintLines,
          maintainHintSize: hintLines == null,
          errorText: UiLanguageText.convertNullable(context, errorText),
          hintStyle: AppTextStyles.bodyBase.copyWith(
            height: 1.3,
            color: chrome.sectionText.withValues(alpha: 0.7),
          ),
          // 提示框裡只有 17 與 15 兩種字級；預設的錯誤訊息是 13。
          errorStyle: AppTextStyles.bodyBase.copyWith(
            height: 1.3,
            color: scheme.error,
          ),
          errorMaxLines: 3,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.md,
          ),
          border: border,
          enabledBorder: border,
          focusedBorder: border,
          errorBorder: border,
          focusedErrorBorder: border,
        ),
      ),
    );
  }
}

/// 底部動作表的一個動作。
class AppSheetAction<T> {
  const AppSheetAction({
    required this.label,
    required this.value,
    this.icon,
    this.subtitle,
    this.destructive = false,
    this.selected = false,
    this.enabled = true,
  });

  final String label;
  final T value;
  final IconData? icon;
  final String? subtitle;
  final bool destructive;

  /// 單選情境中目前選中的項目，右側打勾。
  final bool selected;
  final bool enabled;
}

/// iOS 式底部動作表：動作卡片＋獨立的「取消」卡片，取代簡單的選擇對話框。
Future<T?> showAppActionSheet<T>({
  required BuildContext context,
  String? title,
  String? message,
  required List<AppSheetAction<T>> actions,
  String cancelLabel = '取消',
}) {
  // 面板裡的 MediaQuery 已被移除頂端內距，狀態列高度要先從外層取。
  final topInset = MediaQuery.paddingOf(context).top;
  final origin = PopupOrigin.of(context);
  return pushAppSheet<T>(
    origin: origin,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (context) => origin.wrap(
      _AppActionSheet<T>(
        title: title,
        message: message,
        actions: actions,
        cancelLabel: cancelLabel,
        topInset: topInset,
      ),
    ),
  );
}

class _AppActionSheet<T> extends StatelessWidget {
  const _AppActionSheet({
    required this.title,
    required this.message,
    required this.actions,
    required this.cancelLabel,
    required this.topInset,
  });

  final String? title;
  final String? message;
  final List<AppSheetAction<T>> actions;
  final String cancelLabel;

  /// 外層的狀態列高度；項目很多時卡片頂端才不會頂到狀態列。
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final media = MediaQuery.of(context);
    final scheme = Theme.of(context).colorScheme;
    final hasHeader = title != null || message != null;
    final anySelected = actions.any((a) => a.selected);

    return Padding(
      // 左右和頁面上的卡片、分頁列同一條線。
      padding: EdgeInsets.fromLTRB(
        AppGrouped.margin,
        topInset + AppSpacing.xxxl,
        AppGrouped.margin,
        media.padding.bottom + AppSpacing.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: GlassSurface(
              borderRadius: AppRadius.cardXl,
              grouped: false,
              tint: chrome.popupTint(0.94),
              child: Material(
                type: MaterialType.transparency,
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    if (hasHeader)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xl,
                          vertical: AppSpacing.lg,
                        ),
                        child: Column(
                          children: [
                            if (title != null)
                              UiText(
                                title!,
                                textAlign: TextAlign.center,
                                style: AppTextStyles.uiSm.copyWith(
                                  color: chrome.sectionText,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            if (message != null) ...[
                              if (title != null)
                                const SizedBox(height: AppSpacing.xs),
                              UiText(
                                message!,
                                textAlign: TextAlign.center,
                                style: AppTextStyles.bodySm.copyWith(
                                  color: chrome.sectionText,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i > 0 || hasHeader)
                        Container(
                          height: AppGlass.hairline,
                          color: chrome.popupSeparator,
                        ),
                      GroupedRow(
                        title: actions[i].label,
                        subtitle: actions[i].subtitle,
                        destructive: actions[i].destructive,
                        enabled: actions[i].enabled,
                        showChevron: false,
                        leading: actions[i].icon == null
                            ? null
                            : Icon(
                                actions[i].icon,
                                size: 22,
                                // 危險項目的圖示和文字同為危險色。
                                color: actions[i].destructive
                                    ? (Theme.of(context).brightness ==
                                              Brightness.dark
                                          ? AppPalette.rustDark
                                          : AppPalette.rust)
                                    : scheme.onSurface.withValues(alpha: 0.8),
                              ),
                        trailing: anySelected
                            ? SizedBox(
                                width: 22,
                                child: actions[i].selected
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 22,
                                        color: scheme.primary,
                                      )
                                    : null,
                              )
                            : null,
                        onTap: () =>
                            Navigator.of(context).pop(actions[i].value),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          PressScale(
            scale: 0.95,
            onTap: () => Navigator.of(context).pop(),
            child: GlassSurface(
              borderRadius: AppRadius.cardXl,
              grouped: false,
              tint: chrome.popupTint(0.94),
              child: Material(
                type: MaterialType.transparency,
                child: SizedBox(
                  height: AppGrouped.rowMinHeight + AppSpacing.md,
                  child: Center(
                    child: UiText(
                      cancelLabel,
                      style: AppTextStyles.bodyMd.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
