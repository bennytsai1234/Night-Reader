import 'dart:ui' as ui;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/source_login/remedy_or_retry.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'comic_page_images.dart';

/// 條漫上的一張圖：已經解碼好的直接畫；還沒到時畫骨架（照骨架呼吸），
/// 到了淡入；載不到時寫原因，下面「重試」與「用網頁開啟」，其他張照常
/// 圖從 [ComicPageImages] 來，這裡不讀檔。
class ComicPageView extends StatefulWidget {
  const ComicPageView({
    super.key,
    required this.images,
    required this.imageKey,
    required this.width,
    required this.height,
    required this.onFailed,
    this.onOpenWeb,
    this.remedyFor,
    this.tint,
    this.covered = const AlwaysStoppedAnimation(false),
  });

  final ComicPageImages images;
  final ComicImageKey imageKey;

  /// 這張畫的寬高（邏輯像素），由條漫決定。
  final double width;
  final double height;

  /// 載入失敗或重試時呼叫：失敗那一張要佔約八成螢幕高。
  final ValueChanged<bool> onFailed;

  /// 「用網頁開啟」；沒有網址時是 null，鈕灰著。
  final VoidCallback? onOpenWeb;

  /// 載入失敗時能解決它的那一步（登入、前往驗證）；沒有時是 null。有的話
  /// 「用網頁開啟」讓位給它。
  final SourceFailureRemedy? Function(Object error)? remedyFor;

  /// 深色時的紙色：圖的每個點乘上它，白底變成它、黑線條照樣黑；透明的
  /// 地方維持透明。null 照原色。
  final Color? tint;

  /// 圖到的時候在畫面上就淡入。開書、跳章時紙蓋著（[covered]），圖直接畫
  /// 在紙底下，由掀紙露出來。
  final ValueListenable<bool> covered;

  @override
  State<ComicPageView> createState() => _ComicPageViewState();
}

class _ComicPageViewState extends State<ComicPageView> {
  ui.Image? _image;
  Object? _error;

  /// 圖到的時候這張在畫面上才淡入；畫上去時已經解碼好、或在畫面外解碼
  /// 好的直接顯示。
  bool _fadeIn = false;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(ComicPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.images, widget.images) ||
        oldWidget.imageKey != widget.imageKey) {
      oldWidget.images.removeListener(oldWidget.imageKey, _onChanged);
      _image?.dispose();
      _image = null;
      _error = null;
      _fadeIn = false;
      _attach();
    }
  }

  /// 開始畫 [ComicPageView.imageKey]：好了的直接拿，沒好的登記等通知。這裡
  /// 不回報失敗（建構中不能改條漫的高度）；失敗的高度條漫在通知時已經改過。
  void _attach() {
    final images = widget.images;
    final key = widget.imageKey;
    images.addListener(key, _onChanged);
    _image = images.image(key);
    _error = _image == null ? images.error(key) : null;
    if (_image == null && _error == null) images.want(key);
  }

  void _onChanged() {
    if (!mounted) return;
    final images = widget.images;
    final key = widget.imageKey;
    final image = _image == null ? images.image(key) : null;
    final error = images.error(key);
    if (image != null) {
      setState(() {
        _image = image;
        _error = null;
        _fadeIn = !widget.covered.value && images.isVisible(key);
      });
    } else if (error != null && _error == null) {
      setState(() => _error = error);
      widget.onFailed(true);
    }
  }

  void _retry() {
    setState(() => _error = null);
    widget.onFailed(false);
    widget.images.retry(widget.imageKey);
  }

  @override
  void dispose() {
    widget.images.removeListener(widget.imageKey, _onChanged);
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = Size(widget.width, widget.height);
    if (_error case final error?) {
      final remedy = widget.remedyFor?.call(error);
      return SizedBox.fromSize(
        size: size,
        child: DerivedTheme(
          derive: ReaderMenuStyle.paperThemeOf,
          child: OfflineRetry(
            failures: widget.images.offline,
            place: widget.imageKey,
            onRetry: _retry,
            builder: (_, offline) => ComicLoadError.view(
              title: '這張圖載不到',
              error: error,
              offline: offline,
              onRetry: _retry,
              remedy: remedy,
              more: [
                // 本地漫畫沒有網址，灰著留在原位（ADR 0059）。
                AppStateAction(
                  label: '用網頁開啟',
                  icon: Icons.public_rounded,
                  onPressed: widget.onOpenWeb,
                ),
              ],
            ),
          ),
        ),
      );
    }
    final image = _image;
    final skeleton = SkeletonBox(
      width: size.width,
      height: size.height,
      borderRadius: BorderRadius.zero,
      color: Skeleton.readerColorOf(context),
    );
    if (image == null) return skeleton;
    final picture = RawImage(
      image: image,
      width: size.width,
      height: size.height,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.medium,
      // 畫圖時一起乘上，不另開一層。modulate 連透明度一起乘，透明的
      // 地方不會染成一塊紙色（multiply 會）。
      color: widget.tint,
      colorBlendMode: widget.tint == null ? null : BlendMode.modulate,
    );
    if (!_fadeIn) return picture;
    // 淡入播完就拿掉底下的骨架：不然它一直在呼吸、每幀重畫。
    return Stack(
      children: [
        skeleton,
        _FadeIn(
          onDone: () {
            if (mounted) setState(() => _fadeIn = false);
          },
          child: picture,
        ),
      ],
    );
  }
}

/// 圖到了以 [AppMotion.fade] 淡入，播完不再動。
class _FadeIn extends StatefulWidget {
  const _FadeIn({required this.onDone, required this.child});
  final VoidCallback onDone;
  final Widget child;

  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
  )..forward().whenCompleteOrCancel(() => widget.onDone());
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.fadeCurve,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}

/// 載入失敗時給使用者看的原因。
abstract final class ComicLoadError {
  /// 單張與整本打不開的畫面，畫在閱讀的紙上：第一格是能解決問題的動作
  /// （[RemedyOrRetry]），後面接 [more]。[offline] 時不寫 [title] 與原因，
  /// 直接說手機沒有網路。
  static Widget view({
    required String title,
    required Object error,
    required VoidCallback onRetry,
    required SourceFailureRemedy? remedy,
    bool offline = false,
    List<AppStateAction> more = const [],
  }) => RemedyOrRetry(
    remedy: remedy,
    onRetry: onRetry,
    builder: (_, first) => AppStateView(
      icon: Icons.broken_image_outlined,
      title: offline ? offlineTitle : title,
      description: offline ? offlineHint : describe(error),
      tone: AppStateTone.error,
      actions: [first, ...more],
    ),
  );

  static final _han = RegExp(r'[㐀-鿿]');

  /// 寫給讀者看的中文原因照用；連線錯誤與其他英文原文換成 [userErrorReason]。
  static String describe(Object error) {
    if (error is DioException) return userErrorReason(error);
    final text = error is StateError
        ? error.message
        : error.toString().replaceFirst(RegExp(r'^\w*(Exception|Error): '), '');
    return _han.hasMatch(text) ? text : userErrorReason(error);
  }
}
