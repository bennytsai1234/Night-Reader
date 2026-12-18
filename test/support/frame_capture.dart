// 存下每一幀的畫面：逐格錄影（`frame_recording.dart`）與量測情境開了
// FRAME_RECORD 時（`frame_budget.dart`）共用。每幀的原始像素（RGBA）依序
// 接在 [FrameCapture.dir] 的 `frames.rgba` 後面，寬高在 [FrameCapture.width]、
// [FrameCapture.height]。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class FrameCapture {
  /// [scale] 是存下的畫面相對手機邏輯尺寸的比例：1 是邏輯像素，2 是兩倍
  /// （畫質接近手機實體像素，一格約 5MB）。
  ///
  /// [around] 包住讀像素的那段（在 [WidgetTester.runAsync] 裡呼叫），量測情境
  /// 用它在讀像素時暫停其他 isolate（`frame_budget.dart` 的 FRAME_RECORD）。
  ///
  /// [direct] 時直接照要存的大小畫（一格只畫一次），否則先照實體像素畫再
  /// 縮小（見 [_shoot]）。
  ///
  /// [pixels] 有值時傳送 RGBA1 寬高與逐格標記，0 沿用上一格，1 後接完整像素，不寫錄影檔。
  FrameCapture(
    this.dir, {
    this.scale = 1,
    this.around,
    this.direct = false,
    this.pixels,
    this.batchBytes = 64 * 1024 * 1024,
  }) : _raw = pixels != null
           ? null
           : File(
               '${recordingDirectory(dir).path}'
               '${Platform.pathSeparator}frames.rgba',
             ).openSync(mode: FileMode.write);

  final Directory dir;
  final double scale;
  final bool direct;
  final Future<void> Function(Future<void> Function() readback)? around;
  final RandomAccessFile? _raw;
  final IOSink? pixels;
  bool _sentSize = false;
  int width = 0;
  int height = 0;
  int frames = 0;

  /// 拍好、還沒讀出像素的幀；null 是和前一幀一樣（畫面沒變，沒有重拍）。
  final List<ui.Image?> _pending = [];

  /// 最後一格寫出的像素，畫面沒變的格子照抄。
  Uint8List? _last;

  /// 依畫面大小分批寫入，2 倍手機畫面一批約 12 幀。
  final int batchBytes;

  /// 拍下目前畫面上的這一幀。拍與讀像素都要花真實時間，這段時間裡資料庫
  /// 這類另一個 isolate 的工作照跑，錄到的就和沒錄影時不同（批次作業的
  /// 結果提早一幀回來，動畫整段不見）。量測情境用 [around] 在拍與讀像素時
  /// 暫停其他 isolate；拍用同步的 toImageSync，像素累積到 [batchBytes]
  /// 或錄完（[flush]）才一次讀出，少暫停幾次。
  ///
  /// [unchanged] 是這一格畫面和前一格一樣（量測照圖層判斷的，只會把沒變
  /// 多算成有變，不會反過來）：照抄前一格，不重拍。
  Future<void> capture(WidgetTester tester, {bool unchanged = false}) async {
    var box = tester.renderObject(find.byType(View).first);
    while (!box.isRepaintBoundary) {
      box = box.parent!;
    }
    final ratio = scale / tester.view.devicePixelRatio;
    int dimension(double length) =>
        direct ? (length * ratio).ceil() : (length.ceil() * ratio).round();
    final bounds = box.paintBounds;
    final w = dimension(bounds.width);
    final h = dimension(bounds.height);
    if (frames > 0 && (width != w || height != h)) {
      throw StateError('錄影尺寸改變 ${width}x$height → ${w}x$h');
    }
    width = w;
    height = h;
    if (unchanged && frames > 0) {
      _pending.add(null);
    } else {
      void shoot() {
        final image = _shoot(box, ratio);
        if (image.width != w || image.height != h) {
          image.dispose();
          throw StateError('像素尺寸與錄影不符');
        }
        _pending.add(image);
      }

      final around = this.around;
      if (around == null) {
        shoot();
      } else {
        final before = _pending.length;
        await tester.runAsync(() => around(() async => shoot()));
        if (_pending.length != before + 1) throw StateError('未完成拍攝');
      }
    }
    frames++;
    if ((_pending.length + 1) * width * height * 4 > batchBytes) {
      await flush(tester);
    }
  }

  ui.Image _shoot(RenderObject box, double ratio) {
    final layer = box.debugLayer! as OffsetLayer;
    // 根節點的範圍是實體像素：先照實體像素畫，再縮成要存的尺寸。直接用縮小
    // 的比例畫，定格換場那種貼上去的圖（照裝置像素比拍的）會被縮小，直接畫
    // 的文字與形狀卻是照小尺寸重畫，兩者邊緣不一樣：換上圖、換回真畫面的那
    // 一格整片都在變，畫面其實沒動。
    if (direct) return layer.toImageSync(box.paintBounds, pixelRatio: ratio);
    final full = layer.toImageSync(box.paintBounds);
    try {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        full,
        Offset.zero & Size(full.width.toDouble(), full.height.toDouble()),
        Offset.zero & Size(width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      try {
        return picture.toImageSync(width, height);
      } finally {
        picture.dispose();
      }
    } finally {
      full.dispose();
    }
  }

  static bool _samePixels(Uint8List a, Uint8List b) {
    if (identical(a, b)) return true;
    if ((a.offsetInBytes | b.offsetInBytes) % 4 != 0) return listEquals(a, b);
    return listEquals(Uint32List.sublistView(a), Uint32List.sublistView(b));
  }

  /// 讀出拍好的幀寫進檔案；錄完一段一定要呼叫。
  Future<void> flush(WidgetTester tester) async {
    if (_pending.isEmpty) return;
    final images = [..._pending];
    _pending.clear();
    var written = 0;
    Future<void> readback() async {
      for (final (index, image) in images.indexed) {
        final previous = _last;
        if (image != null) {
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          images[index] = null;
          _last = Uint8List.sublistView(bytes!);
        }
        if (pixels case final sink?) {
          if (!_sentSize) {
            sink.writeln('RGBA1 $width $height');
            _sentSize = true;
          }
          final current = _last!;
          // 每個像素四個通道都要相等，包含透明度；不靠圖層身分推測。
          final repeat = previous != null && _samePixels(previous, current);
          sink.add(repeat ? const [0] : const [1]);
          if (!repeat) sink.add(current);
          await sink.flush();
        } else {
          _raw!.writeFromSync(_last!);
        }
        written++;
      }
    }

    try {
      await tester.runAsync(() => around?.call(readback) ?? readback());
      if (written != images.length) throw StateError('錄影未寫完');
    } finally {
      // 讀取或寫入中斷時，釋放這批還沒處理的影像。
      for (final image in images) {
        image?.dispose();
      }
    }
  }

  void close() {
    for (final image in _pending) {
      image?.dispose();
    }
    _pending.clear();
    _raw?.closeSync();
  }
}

/// 在實際寫入處檢查，涵蓋單獨錄影和指向記憶體檔案系統的連結。
Directory recordingDirectory(Directory dir) {
  dir.createSync(recursive: true);
  if (Platform.isLinux) {
    final result = Process.runSync('stat', ['-f', '-c', '%T', '--', dir.path]);
    final type = result.stdout.toString().trim();
    if (result.exitCode != 0 || type == 'tmpfs' || type == 'ramfs') {
      throw FileSystemException('錄影需要硬碟，請更換輸出資料夾', dir.path);
    }
  }
  return dir;
}
