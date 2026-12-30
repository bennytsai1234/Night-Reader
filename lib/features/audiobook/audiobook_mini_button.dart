import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import 'audiobook_player.dart';
import 'playback_steps.dart';

import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 離開播放器還在播時，書架、發現、我的在搜尋鈕上方浮的圓鈕
/// ：封面縮圖、外圈
/// 是本集收聽進度、中間是暫停／播放。點一下暫停／繼續，往上滑展開成播放器，
/// 往下滑停止播放。
///
/// 從螢幕右緣滑進來、收起時往右滑出去（使用者 2026-11-09 在動畫儀表板上
/// 選）；玻璃只滑動、不淡入（ADR 0022）。被別的頁面蓋著時出現的（從播放器
/// 返回），等露出來、換頁動畫播完，先在畫面外畫好一次、停
/// [AppMotion.stillGap]，再滑進來：第一次畫封面與玻璃的成本落在靜止的
/// 畫面上（ADR 0037 靜止時準備）。播放器停了就收起。
class AudiobookMiniButton extends StatefulWidget {
  const AudiobookMiniButton({
    super.key,
    this.player,
    this.hidden = false,
    this.right = AppGrouped.margin,
  });

  /// 測試換成自己的播放器；平常是 [AudiobookPlayer.instance]。
  final AudiobookPlayer? player;

  /// 分頁列收起時（整頁編輯）跟著往右滑出去，時長與曲線同分頁列沉下。
  final bool hidden;

  /// 圓鈕右緣離螢幕右邊多遠（和疊在主頁上的位置一樣）：滑出時要多移這一段
  /// 才整個離開畫面（平板、分頁列置中時搜尋鈕離右邊很遠）。
  final double right;

  /// 圓鈕的直徑，和搜尋鈕一樣大。
  static double get size => TabBarLook.current.value.searchSize;

  /// 和下面的搜尋鈕之間的距離。
  static const double gap = AppSpacing.md;

  /// 疊在主頁內容上時離內容底緣的距離：搜尋鈕上緣再空 [gap]。[context] 在
  /// 主頁的 [Scaffold] 內容裡，它的底部內距是分頁列整列（含上方的
  /// [FloatingTabBar.topInset]、底下的距離與系統區）；搜尋鈕和整列一樣高。
  static double bottomOf(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom - FloatingTabBar.topInset + gap;

  @override
  State<AudiobookMiniButton> createState() => _AudiobookMiniButtonState();
}

class _AudiobookMiniButtonState extends State<AudiobookMiniButton>
    with SingleTickerProviderStateMixin {
  late final AudiobookPlayer _player =
      widget.player ?? AudiobookPlayer.instance;
  late final AnimationController _shown = AnimationController(
    vsync: this,
    duration: AppMotion.menu,
  );

  /// 最後一次有書的那本：收起動畫播的時候播放器已經沒有書了，封面照它畫。
  Book? _book;
  bool _waiting = false;

  /// 滑進來之前那一段：在畫面外畫好、等一下。
  bool _preparing = false;

  /// 播放器不影響階段的提示（例如通話中按播放沒出聲）。
  late final StreamSubscription<String> _notices;

  @override
  void initState() {
    super.initState();
    _notices = _player.notices.listen(_showNotice);
    _player.addListener(_onPlayer);
    _book = _player.book;
    if (_book != null) _shown.value = 1;
  }

  void _showNotice(String message) {
    if (!mounted) return;
    AppNotice.of(context).show(message);
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayer);
    unawaited(_notices.cancel());
    _shown.dispose();
    super.dispose();
  }

  void _onPlayer() {
    final book = _player.book;
    if (book != null) {
      if (_book?.bookUrl != book.bookUrl) setState(() => _book = book);
      if (_shown.status.isForwardOrCompleted || _waiting) return;
      _waiting = true;
      unawaited(_enter());
    } else if (_shown.value > 0 &&
        !(_shown.status == AnimationStatus.reverse)) {
      _shown.animateBack(0, curve: AppMotion.exitCurve);
    }
  }

  Future<void> _enter() async {
    await TransitionSettled.uncovered(context);
    if (!mounted || _player.book == null) {
      _waiting = false;
      return;
    }
    setState(() => _preparing = true);
    await Future<void>.delayed(AppMotion.stillGap);
    _waiting = false;
    if (!mounted) return;
    setState(() => _preparing = false);
    if (_player.book != null) _shown.animateTo(1, curve: AppMotion.menuCurve);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = TouchRelease.velocityOr(details.velocity)
        .pixelsPerSecond
        .dy;
    final book = _player.book;
    if (book == null) return;
    if (velocity < -200) {
      unawaited(Navigator.of(context).push(BookOpenRoute(book: book)));
    } else if (velocity > 200) {
      unawaited(_player.stop());
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    if (book == null) return const SizedBox.shrink();
    final button = Semantics(
      button: true,
      label: '${context.ui('有聲書：')}${context.zh(book.name)}',
      hint: context.ui('點兩下暫停或繼續，往上滑打開播放器，往下滑結束（記住聽到哪裡）'),
      child: GestureDetector(
        onVerticalDragEnd: _onVerticalDragEnd,
        child: PressScale(
          onTap: () => unawaited(_player.toggle()),
          child: SizedBox.square(
            dimension: AudiobookMiniButton.size,
            child: GlassSurface(
              shape: BoxShape.circle,
              child: _MiniFace(player: _player, book: book),
            ),
          ),
        ),
      ),
    );
    // 分頁列收起與回來時跟著它滑，不直接消失（時長、曲線同 FloatingTabBar）。
    return TweenAnimationBuilder<double>(
      tween: Tween(end: widget.hidden ? 0 : 1),
      duration: AppMotion.menu,
      curve: widget.hidden ? AppMotion.exitCurve : AppMotion.menuCurve,
      child: button,
      builder: (context, bar, child) => _slide(context, bar, child!),
    );
  }

  /// [bar] 是分頁列露出多少（整頁編輯時滑到 0）。
  Widget _slide(BuildContext context, double bar, Widget button) {
    return AnimatedBuilder(
      animation: _shown,
      child: button,
      builder: (context, child) {
        final shown = bar * _shown.value;
        // 準備那一段：畫在螢幕右緣外，看不到，但封面與玻璃都畫過一次。
        if (_preparing && shown <= 0) {
          return IgnorePointer(
            child: Transform.translate(
              offset: Offset(MediaQuery.sizeOf(context).width, 0),
              child: child,
            ),
          );
        }
        // 播放停了才拿掉；只是跟著分頁列收起時留在元件樹裡、不畫（GlassSlide），
        // 滑回來時不必整個重建封面與玻璃。
        if (_shown.value <= 0) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: shown < 1,
          child: GlassSlide(
            shown: shown,
            edge: AxisDirection.right,
            gap: widget.right,
            child: child!,
          ),
        );
      },
    );
  }
}

/// 圓鈕裡面：封面縮圖、外圈本集進度、中間暫停／播放。
class _MiniFace extends StatelessWidget {
  const _MiniFace({required this.player, required this.book});

  final AudiobookPlayer player;
  final Book book;

  static const double _ring = 2.5;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cover = UnifiedCovers.coverOf(book);
    final inner = AudiobookMiniButton.size - _ring * 4;
    return Stack(
      alignment: Alignment.center,
      children: [
        ClipOval(
          child: SizedBox.square(
            dimension: inner,
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: inner,
                height: inner * 7 / 5,
                // 書名用畫面上顯示的（繁簡轉換後），預設封面的星星才和書架上
                // 同一本一樣；封面載不到時也畫有聲書的預設封面。
                child: (cover.url?.trim().isNotEmpty ?? false)
                    ? BookCoverWidget(
                        coverUrl: cover.url,
                        origin: cover.origin,
                        bookName: context.zh(book.name),
                        bookUrl: book.bookUrl,
                        kind: BookSourceKind.audio,
                        width: inner,
                        height: inner * 7 / 5,
                      )
                    : DefaultBookCover(
                        bookName: context.zh(book.name),
                        bookUrl: book.bookUrl,
                        kind: BookSourceKind.audio,
                      ),
              ),
            ),
          ),
        ),
        // 封面上墊一層暗色，圖示在任何封面上都看得清楚。
        Container(
          width: inner,
          height: inner,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0x66000000),
          ),
        ),
        ListenableBuilder(
          listenable: player,
          builder: (context, _) => Icon(
            player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 26,
            color: Colors.white,
          ),
        ),
        // 總長也要聽：有些音檔開好才知道總長，停著時位置不會再回報。
        ListenableBuilder(
          listenable: player,
          builder: (context, _) => PlaybackSteps(
            position: player.position,
            total: player.duration,
            // 外圈一格一個實體像素。
            steps:
                (AudiobookMiniButton.size *
                        math.pi *
                        MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
            builder: (context, at) {
              final total = player.duration?.inMilliseconds ?? 0;
              final progress = total <= 0
                  ? 0.0
                  : (at.inMilliseconds / total).clamp(0.0, 1.0);
              return CustomPaint(
                size: Size.square(AudiobookMiniButton.size - _ring * 2),
                painter: _RingPainter(
                  progress: progress,
                  color: scheme.primary,
                  track: scheme.onSurface.withValues(alpha: 0.12),
                  width: _ring,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.progress,
    required this.color,
    required this.track,
    required this.width,
  });

  final double progress;
  final Color color;
  final Color track;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect.deflate(width / 2),
      0,
      math.pi * 2,
      false,
      paint..color = track,
    );
    if (progress <= 0) return;
    canvas.drawArc(
      rect.deflate(width / 2),
      -math.pi / 2,
      math.pi * 2 * progress,
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.track != track;
}
