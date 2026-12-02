import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_js/flutter_js.dart' show JsInterruptFlag;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/js/extensions/js_crypto_extensions.dart';
import 'package:night_reader/core/engine/js/extensions/js_file_extensions.dart';
import 'package:night_reader/core/engine/js/js_engine.dart';
import 'package:night_reader/core/engine/js/replacement_js.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/engine/web_book/illustration_fetcher.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;

import '../../test_helper.dart';

/// 書源程式（規則 JS）的時間與記憶體上限（#693）：碰到上限只讓這條規則
/// 失敗（[RuleJsResourceLimitException]），跑它的 JS 環境下次重建，其他規則
/// 照跑。要停住等網路的上限在 `source_isolate_test.dart`。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();
  final skip = quickJsUnavailableReason();
  // 停得下正在跑的純 JS（Linux 的測試函式庫可以，Windows 的不行）。
  final interruptSkip =
      skip ?? (JsInterruptFlag.supported ? null : '這個平台停不下正在跑的 JS');
  // 限得住 QuickJS 的記憶體（Windows 的測試函式庫不行，一直配置的規則會用光
  // 整台電腦的記憶體）。
  final memorySkip =
      skip ?? (JsInterruptFlag.memoryLimitSupported ? null : '這個平台限不住 JS 的記憶體');

  final source = BookSource(
    bookSourceUrl: 'https://limits.test',
    bookSourceName: '上限',
  );

  setUp(() {
    RuleJsBudget.computeLimit = RuleJsBudget.defaultComputeLimit;
    JsEngine.memoryLimit = JsEngine.defaultMemoryLimit;
  });
  tearDown(() {
    RuleJsBudget.computeLimit = RuleJsBudget.defaultComputeLimit;
    JsEngine.memoryLimit = JsEngine.defaultMemoryLimit;
  });

  Matcher overLimit(RuleJsLimit limit) => throwsA(
    isA<RuleJsResourceLimitException>().having((e) => e.limit, 'limit', limit),
  );

  JsEngine engine() {
    final engine = JsEngine(source: source);
    addTearDown(engine.dispose);
    return engine;
  }

  test('有記憶體上限時 JS 引擎照樣建得起來', () {
    // 函式庫沒有設記憶體上限的函式時引擎建不起來，規則全部改走模擬結果。
    final js = engine();
    expect(js.isAvailable, isTrue);
    expect(js.evaluate('1 + 1'), 2);
  }, skip: skip);

  test('規則 JS 沒有 setTimeout（同 Legado）', () {
    expect(engine().evaluate('typeof setTimeout'), 'undefined');
  }, skip: skip);

  group('純 JS 跑太久', () {
    setUp(() => RuleJsBudget.computeLimit = const Duration(milliseconds: 300));

    test('停下來、以執行太久失敗，規則自己的 try 接不住', () {
      final js = engine();
      final watch = Stopwatch()..start();
      expect(
        () => js.evaluate('try { while (true) {} } catch (e) { "接住了" }'),
        overLimit(RuleJsLimit.time),
      );
      // 不改走補 return 的寫法再跑一次。
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    }, skip: interruptSkip);

    test('之後同一個引擎重建，規則照跑', () {
      final js = engine();
      expect(() => js.evaluate('while (true) {}'), overLimit(RuleJsLimit.time));
      expect(js.evaluate('var a = 2; a * 3'), 6);
    }, skip: interruptSkip);
  });

  group('記憶體用太多', () {
    test('一直配置的規則以用掉太多記憶體失敗，之後照跑', () {
      JsEngine.memoryLimit = 32 << 20;
      final js = engine();
      expect(
        () => js.evaluate('var a = []; while (true) a.push({n: a.length}); 1'),
        overLimit(RuleJsLimit.memory),
      );
      expect(js.evaluate('[1, 2, 3].length'), 3);
    }, skip: memorySkip);

    test('交給規則的值太大時不交給 QuickJS 解析', () {
      // 解析到一半用光記憶體時 QuickJS 會讓整個程序當掉；這裡先擋下。
      JsEngine.memoryLimit = 8 << 20;
      expect(
        () => IllustrationFetcher.decodeWith(
          'result',
          source,
          null,
          'https://limits.test/a.jpg',
          _randomBytes(2 << 20),
        ),
        overLimit(RuleJsLimit.memory),
      );
    }, skip: skip);

    // JsEngine.memoryLimit 的依據：一張圖解密約用掉圖的 20 倍。
    test(
      '預設上限解得開 8 MiB 的圖',
      () {
        final image = _randomBytes(8 << 20);
        final decoded = IllustrationFetcher.decodeWith(
          'for (var i = 0; i < result.length; i++) result[i] = result[i] ^ 7; '
              'result',
          source,
          null,
          'https://limits.test/a.jpg',
          image,
        );
        expect(decoded, hasLength(image.length));
        expect(decoded![0], image[0] ^ 7);
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('Dart 這邊的工具', () {
    test('隨機位元組要太多時規則失敗', () {
      final js = engine();
      expect(
        js.evaluate(
          'new Packages.java.security.SecureRandom().generateSeed(16).length',
        ),
        16,
      );
      expect(
        () => js.evaluate(
          'new Packages.java.security.SecureRandom()'
          '.generateSeed(${maxRandomBytes + 1}).length',
        ),
        overLimit(RuleJsLimit.memory),
      );
    }, skip: skip);

    test(
      '解壓照實際解出的量算，解出太多時規則失敗',
      () {
        final js = engine();
        String gunzip(List<int> plain) =>
            'java.gzipToString(${gzip.encode(plain)}, "UTF-8").length';
        expect(js.evaluate(gunzip(List.filled(1000, 0x61))), 1000);
        // 一小段解出上限好幾倍的零。
        expect(
          () => js.evaluate(gunzip(Uint8List(maxInflatedBytes * 4))),
          overLimit(RuleJsLimit.memory),
        );
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    group('檔案', () {
      late Directory root;
      late String files;
      setUpAll(() {
        root = Directory.systemTemp.createTempSync('rule_js_limits');
        AppStoragePaths.useRoots((
          documents: root.path,
          support: root.path,
          temporary: root.path,
        ));
        files = AppStoragePaths.knownSourceFilesPath!;
        Directory(files).createSync(recursive: true);
      });
      tearDownAll(() => root.deleteSync(recursive: true));

      test('讀太大的文字檔時規則失敗', () {
        File(p.join(files, 'small.txt')).writeAsStringSync('夜讀');
        File(p.join(files, 'big.txt'))
            .writeAsBytesSync(Uint8List(maxRuleTextBytes + 1));
        final js = engine();
        expect(js.evaluate('java.readTxtFile("small.txt")'), '夜讀');
        expect(
          () => js.evaluate('java.readTxtFile("big.txt")'),
          overLimit(RuleJsLimit.memory),
        );
      }, skip: skip);

      test(
        '壓縮檔照實際解出的量算，解出太多時規則失敗',
        () {
          // 壓縮後很小、解開是一個檔的上限的兩倍。
          final archive = Archive()
            ..add(
              ArchiveFile.bytes('a.txt', Uint8List(maxUnzipEntryBytes * 2)),
            );
          File(p.join(files, 'bomb.zip'))
              .writeAsBytesSync(ZipEncoder().encodeBytes(archive));
          expect(
            File(p.join(files, 'bomb.zip')).lengthSync(),
            lessThan(1 << 20),
          );
          expect(
            () => engine().evaluate('java.unzipFile("bomb.zip")'),
            overLimit(RuleJsLimit.memory),
          );
        },
        skip: skip,
        timeout: const Timeout(Duration(minutes: 2)),
      );
    });
  });

  test('巢狀的規則碰到上限，外層規則一樣失敗', () {
    JsEngine.memoryLimit = 32 << 20;
    final rule = AnalyzeRule(source: source)
        .setContent('<p>x</p>', baseUrl: 'https://limits.test/');
    addTearDown(rule.dispose);
    expect(
      () => rule.getString(
        '@js:try { java.getString("@js:var a = []; '
        'while (true) a.push({n: a.length}); 1") } catch (e) {} "外層照常"',
      ),
      // 規則解析的錯誤包著它，書源校驗看得到（`issueFromException`）。
      throwsA(
        isA<ParsingException>().having(
          (e) => e.originalError,
          'originalError',
          isA<RuleJsResourceLimitException>().having(
            (e) => e.limit,
            'limit',
            RuleJsLimit.memory,
          ),
        ),
      ),
    );
  }, skip: memorySkip);

  group('替換規則的 @js:', () {
    setUp(() => RuleJsBudget.computeLimit = const Duration(milliseconds: 300));

    test('碰到上限過一次的，之後直接略過', () {
      const code = 'while (true) {} result';
      expect(() => runReplacementJs(code, 'x'), overLimit(RuleJsLimit.time));
      final watch = Stopwatch()..start();
      expect(() => runReplacementJs(code, 'y'), overLimit(RuleJsLimit.time));
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 100)));
      // 別的程式照跑。
      expect(runReplacementJs('result + "!"', 'z'), 'z!');
    }, skip: interruptSkip);
  });
}

Uint8List _randomBytes(int length) {
  final random = Random(1);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}
