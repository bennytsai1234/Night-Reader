// 開 App 骨架長出與呼吸的工作量與繪製紀錄（ADR 0036）：證明骨架呼吸掉幀修好了
// 的框架裡不受量測雜訊影響的兩層。帶 `frame_budget` 標籤，平常的全套測試
// 跳過。
//
//   tool/flutter_test.sh --run-skipped -t frame_budget test/frame_budget/launch_skeleton_work_test.dart
// SKELETON_OUT 寫工作量與幾何 JSON，SKELETON_BASE 讀同格式基準。
//
// 1. 工作量：手機（393 寬，書架 3 欄）與平板（1280 寬，4 欄）各開一次 App，
//    每一幀記下哪些骨架元件（[SkeletonBox]、[SkeletonShapes]）重畫了
//    （[debugOnProfilePaint]），再把它們各畫一次到錄製用的畫布，數畫了幾個
//    形狀（含卡片底）、用了幾道不同的漸層。兩種寬度要一樣的：骨架長出每一幀
//    最多重畫的形狀數（第一幀不算：骨架第一次出現，總要畫一次），與骨架
//    呼吸每一幀最多用的漸層數（漸層要照骨架算，不照方塊算）。量不到時失敗，
//    不當成 0 通過：長出或呼吸少於兩幀、長出第一幀沒有形狀、呼吸沒有形狀或
//    漸層、平板呼吸重畫的形狀沒有比手機多。書架在骨架長完時已經讀到就不
//    呼吸（ADR 0035），所以長出前先把書架切回載入中、下一次讀取停在
//    [_HeldShelfBookDao.hold] 上：骨架照上次讀到的 30 本畫，長完照 ADR 0035
//    呼吸等資料，呼吸量夠了才放行。
// 2. 選填基準按裝置逐幀核對骨架幾何、進度、底色與漸層有無。
@Tags(['frame_budget'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/main.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/screenshot.dart';

const _frame = Duration(milliseconds: 16);

const _sizes = {'phone': Size(393, 852), 'tablet': Size(1280, 880)};

/// 一幀：在哪一段、這一段的第幾幀、重畫了幾個骨架形狀、用了幾道漸層。
class _Frame {
  _Frame(this.segment, this.index, this.work);

  final String segment;
  final int index;
  final _Work work;

  Map<String, Object> toJson() => {
    'segment': segment,
    'index': index,
    'shapes': work.shapes,
    'gradients': work.gradients,
  };
}

/// 一幀裡骨架的工作量：畫了幾個形狀、用了幾道不同的漸層。
typedef _Work = ({int shapes, int gradients});

/// 畫面上所有骨架元件畫圖的那一個 render object。
Set<RenderObject> _skeletonPainters() {
  final found = <RenderObject>{};
  for (final element in find.byType(SkeletonShapes).evaluate()) {
    found.add(element.renderObject!);
  }
  // SkeletonBox 是外面一層定大小、裡面一個畫圖的元件：往下取到最裡面。
  for (final element in find.byType(SkeletonBox).evaluate()) {
    found.add(_innermost(element.renderObject!));
  }
  return found;
}

RenderObject _innermost(RenderObject object) {
  var current = object;
  while (current is RenderObjectWithChildMixin && current.child != null) {
    current = current.child!;
  }
  return current;
}

/// 把這一幀重畫的骨架元件各畫一次到錄製用的畫布，數形狀與不同的漸層。
_Work _workOf(Iterable<RenderObject> painted) {
  var shapes = 0;
  final gradients = Set<Shader>.identity();
  for (final object in painted) {
    final canvas = TestRecordingCanvas();
    object.paint(TestRecordingPaintingContext(canvas), Offset.zero);
    for (final call in canvas.invocations) {
      if (call.invocation.memberName != #drawRRect) continue;
      shapes++;
      final paint = call.invocation.positionalArguments[1] as Paint;
      if (paint.shader case final shader?) gradients.add(shader);
    }
  }
  return (shapes: shapes, gradients: gradients.length);
}

Iterable<List<num>> _geometry(RenderObject object) sync* {
  final canvas = TestRecordingCanvas();
  object.paint(TestRecordingPaintingContext(canvas), Offset.zero);
  final transform = object.getTransformTo(null);
  for (final call in canvas.invocations) {
    if (call.invocation.memberName != #drawRRect) continue;
    final args = call.invocation.positionalArguments;
    final shape = args[0] as RRect;
    final rect = MatrixUtils.transformRect(transform, shape.outerRect);
    final paint = args[1] as Paint;
    yield [
      rect.left,
      rect.top,
      rect.right,
      rect.bottom,
      shape.tlRadiusX,
      paint.color.toARGB32(),
      if (paint.shader != null) 1,
    ];
  }
}

String _label(String segment) => segment == 'grow' ? '長出' : '呼吸';

/// 書架讀取要等 [hold] 放行才真的讀；null 時照常。開 App 的第一次讀取照常，
/// 之後測試要安排「骨架長完時書架還沒讀到」（ADR 0035）：拿掉 [BookshelfProvider.books]、
/// 把 [hold] 放上再讀一次，骨架仍照上次讀到的本數與書名畫。
class _HeldShelfBookDao extends BookDao {
  _HeldShelfBookDao(super.db);

  Completer<void>? hold;

  @override
  Future<List<Book>> getInBookshelf() async {
    final wait = hold;
    if (wait != null) await wait.future;
    return super.getInBookshelf();
  }
}

/// 這一幀在進場的哪一段；進場還沒開始或已經開始換成內容時是 null。長完停
/// 拍定格畫面時頁首與分頁列會暫時換成真的（[LaunchEntranceMotion.revealed]），
/// 那幾幀還在長完停。
String? _segmentOf(LaunchEntranceMotion? entrance) {
  if (entrance == null || entrance.revealStarted) return null;
  final grow = entrance.skeleton;
  if (grow.value == 0) return null;
  if (!grow.isCompleted) return 'grow';
  return entrance.breathing.value ? 'breath' : 'settled';
}

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('skeleton work per frame does not grow with the shelf', (
    tester,
  ) async {
    final out = switch (Platform.environment['SKELETON_OUT']) {
      final path? => Directory(path),
      null => null,
    };
    final base = switch (Platform.environment['SKELETON_BASE']) {
      final path? => Directory(path),
      null => null,
    };
    if (out != null) {
      out.createSync(recursive: true);
      if (['work', 'geometry'].any(
        (kind) => _sizes.keys.any(
          (name) =>
              FileSystemEntity.typeSync(
                '${out.path}/${kind}_$name.json',
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound,
        ),
      )) {
        fail('SKELETON_OUT 已有骨架量測結果，請指定新的輸出目錄');
      }
    }

    setUpScreenshot(tester, devicePixelRatio: 1);
    final covers = coverDirectory();
    late final _HeldShelfBookDao shelfDao;
    await tester.runAsync(() async {
      await setUpApp();
      // 書架的讀取換成測試可以停住的那一個（開 App 的第一次照常讀）。
      shelfDao = _HeldShelfBookDao(getIt<AppDatabase>());
      getIt
        ..unregister<BookDao>()
        ..registerSingleton<BookDao>(shelfDao);
      await seedLibrary();
      await seedMoreBooks(24);
      await seedCovers(covers);
      // 網格才比得出寬度：手機 3 欄、平板 4 欄（預設的列表兩邊一樣多張）。
      await resetPrefs({'bookshelf_is_grid': true});
    });

    final worst = <String, int>{};
    // 呼吸每幀最多重畫的形狀數：平板要比手機多，兩邊漸層數一樣才有意義。
    final breathShapes = <String, int>{};
    for (final MapEntry(key: name, value: size) in _sizes.entries) {
      tester.view
        ..physicalSize = size
        ..padding = const FakeViewPadding(top: 32, bottom: 24)
        ..viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      await tester.pumpWidget(
        MultiProvider(
          providers: AppProviders.providers,
          child: const NightReaderApp(),
        ),
      );
      final frames = <_Frame>[];
      final counts = <String, int>{};
      final samples = <Map<String, Object>>[];
      BookshelfProvider? provider;
      var holding = false;
      for (var i = 0; i < 600; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        final painted = <RenderObject>{};
        debugOnProfilePaint = painted.add;
        try {
          await tester.pump(_frame);
        } finally {
          debugOnProfilePaint = null;
        }
        final shelf = find.byType(BookshelfPage).evaluate();
        final entrance = shelf.isEmpty
            ? null
            : LaunchEntrance.maybeOf(shelf.first);
        if (shelf.isNotEmpty) {
          provider ??= Provider.of<BookshelfProvider>(
            shelf.first,
            listen: false,
          );
        }
        // 骨架長完時書架資料已經到了就不呼吸（ADR 0035）。第一次讀取在長出前
        // 已經讀到 30 本、骨架照它們畫；這裡在長出前把書架切回載入中，讓
        // 換場前的這次讀取停在 [shelfDao] 上，長完才會照 ADR 0035 呼吸等它。
        if (!holding &&
            provider != null &&
            entrance != null &&
            entrance.skeleton.value == 0 &&
            !provider.isLoading &&
            provider.books.isNotEmpty) {
          holding = true;
          provider.books = [];
          shelfDao.hold = Completer<void>();
          unawaited(provider.loadBooks());
        }
        if (entrance?.revealStarted ?? false) break;
        final segment = _segmentOf(entrance);
        if (segment == null) continue;
        final index = counts[segment] = (counts[segment] ?? -1) + 1;
        // 呼吸量到三幀了：放行讀取，資料回來後照 ADR 0035 收住呼吸、在靜止
        // 的骨架底下準備、換場；收住前還是呼吸，繼續量。
        if (segment == 'breath' && index >= 2) {
          shelfDao.hold?.complete();
          shelfDao.hold = null;
        }
        final skeletons = _skeletonPainters();
        frames.add(
          _Frame(segment, index, _workOf(painted.where(skeletons.contains))),
        );
        if (segment != 'settled' && (out != null || base != null)) {
          samples.add({
            'segment': segment,
            'index': index,
            'progress': entrance!.skeleton.value,
            'shapes': [for (final object in skeletons) ..._geometry(object)],
          });
        }
      }
      if (base != null) {
        final file = File('${base.path}/geometry_$name.json');
        final expected = jsonDecode(file.readAsStringSync()) as List;
        expect(samples, hasLength(expected.length), reason: '$name 骨架幀數改變');
        for (final (index, sample) in samples.indexed) {
          expect(
            sample,
            expected[index],
            reason: '$name 第 $index 幀骨架位置、顏色或進度改變',
          );
        }
      }
      if (out != null) {
        File('${out.path}/geometry_$name.json')
            .writeAsStringSync(jsonEncode(samples));
        await tester.runAsync(
          () => File('${out.path}/work_$name.json').writeAsString(
            jsonEncode([for (final frame in frames) frame.toJson()]),
          ),
        );
      }

      for (final segment in ['grow', 'breath']) {
        final measured = [
          for (final frame in frames)
            if (frame.segment == segment) frame,
        ];
        // 長出第一幀不算，至少要再量到一幀才有東西可比。
        expect(
          measured.length,
          greaterThanOrEqualTo(2),
          reason: '$name 的骨架${_label(segment)}只量到 ${measured.length} 幀',
        );
        final rest = measured.skip(segment == 'grow' ? 1 : 0).toList();
        final shapes = [for (final frame in rest) frame.work.shapes];
        final gradients = [for (final frame in rest) frame.work.gradients];
        final first = measured.first.work;
        // 真的量到骨架在畫：長出第一幀骨架第一次出現，呼吸時每個形狀照著
        // 漸層重畫。都是 0 代表量測沒接上（例如重畫的紀錄被別的東西蓋掉），
        // 不是工作量和方塊數無關。
        if (segment == 'grow') {
          expect(first.shapes, greaterThan(0), reason: '$name 長出第一幀沒量到形狀');
        } else {
          expect(
            shapes.reduce(math.max),
            greaterThan(0),
            reason: '$name 呼吸沒量到形狀',
          );
          expect(
            gradients.reduce(math.max),
            greaterThan(0),
            reason: '$name 呼吸沒量到漸層',
          );
          breathShapes[name] = shapes.reduce(math.max);
        }
        worst['$name/$segment'] = segment == 'grow'
            ? shapes.reduce(math.max)
            : gradients.reduce(math.max);
        // ignore: avoid_print
        print(
          '$name ${_label(segment)}：${measured.length} 幀，第一幀重畫 '
          '${first.shapes} 個形狀、${first.gradients} 道漸層；之後每幀重畫'
          '最多 ${shapes.reduce(math.max)} 個形狀、'
          '${gradients.reduce(math.max)} 道漸層。形狀：$shapes；漸層：$gradients',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
      // 下載服務是單例，跨兩次開 App；等上一次排的工作跑完（同開 App 量測）。
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(seconds: 1));
      }
    }

    expect(
      breathShapes['tablet'],
      greaterThan(breathShapes['phone']!),
      reason: '平板的書架方塊沒有比手機多，比不出漸層數跟不跟著方塊數變',
    );
    for (final segment in ['grow', 'breath']) {
      expect(
        worst['tablet/$segment'],
        worst['phone/$segment'],
        reason:
            '骨架${_label(segment)}每一幀'
            '${segment == 'grow' ? '重畫的形狀' : '用的漸層'}數跟著書架的方塊數'
            '變多（手機 3 欄、平板 4 欄）',
      );
    }

    // 讓 App 留下的計時器（下載排程、重試）跑完，測試才能正常結束。
    await tester.pump(const Duration(minutes: 1));
  });
}
