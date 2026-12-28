import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:night_reader/features/reader/features/settings/evening_text.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/shared/theme/app_style.dart';

/// 只讓正文與字下的底色收到換色通知。選單、紙、頁首頁尾和其他閱讀器
/// 照原來的風格，不經這個時鐘。
class ReaderTextColors extends StatefulWidget {
  const ReaderTextColors({
    super.key,
    required this.palette,
    required this.enabled,
    required this.manualNight,
    required this.playing,
    required this.sentence,
    required this.builder,
    this.now = DateTime.now,
  });

  final StylePalette palette;
  final bool enabled;
  final int? manualNight;
  final bool playing;
  final ReaderTtsHighlight? sentence;
  final Widget Function(Color color) builder;
  final DateTime Function() now;

  static StylePalette of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TextPalette>()?.palette ??
      StylePalette.of(context);

  @override
  State<ReaderTextColors> createState() => _ReaderTextColorsState();
}

class _ReaderTextColorsState extends State<ReaderTextColors>
    with WidgetsBindingObserver {
  static final _nightContrast = NightTextStyle.midnight
      .paletteFor(Brightness.dark, AppAccent.theme)
      .highlightContrast;

  Timer? _timer;
  Color? _automatic;
  bool _onstage = false;
  bool _scrolling = false;
  bool _pending = false;

  bool get _enabled =>
      widget.enabled && widget.palette.brightness == Brightness.dark;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onstage = TickerMode.valuesOf(context).enabled;
    _readClock(immediate: true);
  }

  @override
  void didUpdateWidget(ReaderTextColors oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.manualNight != widget.manualNight ||
        oldWidget.palette != widget.palette) {
      _readClock(immediate: true);
    } else if (_pending &&
        (!widget.playing ||
            (widget.sentence != null &&
                widget.sentence != oldWidget.sentence))) {
      _readClock(sentenceBreak: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _tick();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _tick();

  void _tick() {
    final previous = _automatic;
    _readClock();
    if (_automatic != previous) setState(() {});
  }

  void _readClock({bool immediate = false, bool sentenceBreak = false}) {
    _timer?.cancel();
    if (!_enabled) {
      _automatic = null;
      _pending = false;
      return;
    }
    final state = WidgetsBinding.instance.lifecycleState;
    if (!_onstage || (state != null && state != AppLifecycleState.resumed)) {
      return;
    }
    final now = widget.now();
    // 同頁首時鐘每整分重讀，換時區、調時或跨過夏令時間直接算當下那一階。
    _timer = Timer(untilNextClockMinute(now), _tick);
    final next = EveningText.colorAt(
      now,
      widget.palette,
      manualNight: widget.manualNight,
    );
    _pending =
        next != _automatic &&
        !immediate &&
        (_scrolling || (widget.playing && !sentenceBreak));
    if (!_pending) _automatic = next;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    // 拖動、放手慣性和翻頁都到 ScrollEnd 才停。自動捲動每拍走完就已停，
    // 可以在兩拍之間換色。
    if (notification is ScrollStartNotification) _scrolling = true;
    if (notification is ScrollEndNotification) {
      _scrolling = false;
      if (_pending && !widget.playing) {
        // 最後一拍仍有位移，等那一拍畫完，和下一次手勢撞上就繼續等。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pending) _tick();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final palette = _automatic == null
        ? widget.palette
        : widget.palette.copyWith(
            readerText: _automatic,
            highlightContrast: () => _nightContrast,
          );
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: _TextPalette(
        palette: palette,
        child: widget.builder(palette.readerText),
      ),
    );
  }
}

class _TextPalette extends InheritedWidget {
  const _TextPalette({required this.palette, required super.child});
  final StylePalette palette;

  @override
  bool updateShouldNotify(_TextPalette oldWidget) =>
      oldWidget.palette != palette;
}
