import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/screen/reader_device_channel.dart';
import 'package:night_reader/shared/widgets/screen_dim.dart';

/// 閱讀器露在畫面上時，套用閱讀器自己的螢幕常亮、背光、加暗與螢幕方向；被整頁
/// 蓋住（全域設定、書籍詳情）或關掉時恢復系統設定，回到閱讀器再套用。
///
/// 「蓋住」看 [TickerMode]：Overlay 會關掉被不透明頁面完全遮住的頁面的
/// TickerMode；選單、底部面板與對話框不遮滿，不算離開閱讀器。
///
/// 整個 App 只有一個視窗：最後露出來的閱讀器擁有它，只有擁有者的設定送進
/// 視窗。換源、從書籍詳情回來時新的閱讀頁取代舊的，舊頁在新頁套用之後才
/// 被蓋住、拆掉，那時它已經不是擁有者，不會把新頁的設定蓋回系統設定。
class ReaderWindowSettings extends StatefulWidget {
  const ReaderWindowSettings({
    super.key,
    required this.keepScreenOn,
    required this.backlight,
    required this.dim,
    required this.orientation,
    required this.child,
  });

  final bool keepScreenOn;

  /// 視窗背光（0–1）；null 是跟隨系統。
  final double? backlight;

  /// 整個畫面疊上的黑色（0–1，見 [ScreenDim]）；0 是不疊。
  final double dim;
  final ReaderOrientation orientation;
  final Widget child;

  @override
  State<ReaderWindowSettings> createState() => _ReaderWindowSettingsState();
}

typedef _Window = ({
  bool keepScreenOn,
  double? backlight,
  double dim,
  ReaderOrientation orientation,
});

const _Window _system = (
  keepScreenOn: false,
  backlight: null,
  dim: 0,
  orientation: ReaderOrientation.system,
);

class _ReaderWindowSettingsState extends State<ReaderWindowSettings> {
  /// 露在畫面上的閱讀器，依露出的先後排；最後一個是擁有者。重建不改順序：
  /// 換頁動畫中舊頁還露著、跟著重建，也不會把擁有權搶回去。
  static final List<_ReaderWindowSettingsState> _shown = [];

  /// 最後一次送給視窗的值；沒送過時等於系統設定。
  static _Window _sent = _system;

  ScreenDimState? _screenDim;

  _Window get _wanted => (
    keepScreenOn: widget.keepScreenOn,
    backlight: ReaderDeviceChannel.supportsWindowBrightness
        ? widget.backlight
        : null,
    dim: widget.dim,
    orientation: widget.orientation,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenDim = ScreenDim.maybeOf(context);
    _sync(fade: true);
  }

  @override
  void didUpdateWidget(covariant ReaderWindowSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(fade: false);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  /// [fade]：剛露出或被蓋住時加暗用淡的；設定改了（拖亮度條）立刻跟上。
  void _sync({required bool fade}) {
    if (!TickerMode.valuesOf(context).enabled) {
      _release();
      return;
    }
    if (!_shown.contains(this)) _shown.add(this);
    if (identical(_shown.last, this)) _apply(_wanted, fade: fade);
  }

  /// 不再露出：擁有者交給前一個還露著的閱讀器，沒有就恢復系統設定。
  void _release() {
    final wasOwner = _shown.isNotEmpty && identical(_shown.last, this);
    if (!_shown.remove(this) || !wasOwner) return;
    _apply(_shown.isEmpty ? _system : _shown.last._wanted, fade: true);
  }

  void _apply(_Window next, {required bool fade}) {
    final sent = _sent;
    _sent = next;
    if (next.keepScreenOn != sent.keepScreenOn) {
      unawaited(ReaderDeviceChannel.setKeepScreenOn(next.keepScreenOn));
    }
    if (next.backlight != sent.backlight) {
      unawaited(ReaderDeviceChannel.setWindowBrightness(next.backlight));
    }
    if (next.dim != sent.dim) {
      fade ? _screenDim?.fadeTo(next.dim) : _screenDim?.jumpTo(next.dim);
    }
    if (next.orientation != sent.orientation) {
      unawaited(
        SystemChrome.setPreferredOrientations(next.orientation.preferred),
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
