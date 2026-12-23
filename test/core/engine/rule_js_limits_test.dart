import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:convert/convert.dart' show hex;
import 'package:flutter_js/flutter_js.dart' show JsInterruptFlag;
import 'package:flutter/foundation.dart' show debugPrint;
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

import '../../support/heavy.dart';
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
      final runs = _countJsRuns();
      expect(
        () => js.evaluate(
          'java.log("跑了"); try { while (true) {} } catch (e) { "接住了" }',
        ),
        overLimit(RuleJsLimit.time),
      );
      // 不改走補 return 的寫法再跑一次。
      expect(runs(), 1);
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

    // JsEngine.memoryLimit 的依據：一張圖解密約用掉圖的 20 倍，完整範圍
    // 用 8 MiB 的圖核對。
    test(
      '預設上限解得開大圖',
      () {
        // 這裡只看記憶體；電腦忙的時候大圖會先碰到時間上限。
        RuleJsBudget.computeLimit = const Duration(minutes: 1);
        final image = _randomBytes((heavyTests ? 8 : 1) << 20);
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

      // 不是 deflate 的項目（bzip2）也邊解邊數，不先整個解完。
      test(
        'bzip2 的項目解出太多時規則失敗，小的照讀',
        () {
          String zipHex(int size) {
            final archive = Archive()
              ..add(
                ArchiveFile.bytes('a.bin', Uint8List(size))
                  ..compression = CompressionType.bzip2,
              );
            return hex.encode(ZipEncoder().encodeBytes(archive));
          }

          final js = engine();
          expect(
            js.evaluate(
              'java.getZipByteArrayContent("${zipHex(1000)}", "a.bin").length',
            ),
            1000,
          );
          expect(
            () => js.evaluate(
              'java.getZipByteArrayContent('
              '"${zipHex(maxRuleByteArray * 2)}", "a.bin").length',
            ),
            overLimit(RuleJsLimit.memory),
          );
        },
        skip: skip,
        timeout: const Timeout(Duration(minutes: 2)),
      );
    });
  });

  test('交給規則的值太大時，編成字面值之前就擋下', () {
    // 估得出很大的值（一億個位元組）不會先組成幾百 MB 的字串。
    final js = engine();
    expect(
      () => js.evaluate('1', context: {'result': _HugeBytes(100 << 20)}),
      overLimit(RuleJsLimit.memory),
    );
    expect(js.evaluate('1 + 1'), 2);
  }, skip: skip);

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
      const code = 'java.log("跑了"); while (true) {} result';
      final runs = _countJsRuns();
      expect(() => runReplacementJs(code, 'x'), overLimit(RuleJsLimit.time));
      expect(runs(), 1);
      // 第二次不再進 JS，直接丟出。
      expect(() => runReplacementJs(code, 'y'), overLimit(RuleJsLimit.time));
      expect(runs(), 1);
      // 別的程式照跑。
      expect(runReplacementJs('result + "!"', 'z'), 'z!');
    }, skip: interruptSkip);
  });
}

/// 數規則 JS 的 `java.log("跑了")` 印了幾次（它經 [debugPrint] 印出）。
int Function() _countJsRuns() {
  final original = debugPrint;
  var runs = 0;
  debugPrint = (message, {wrapWidth}) {
    if (message != null &&
        message.contains('JS_LOG') &&
        message.contains('跑了')) {
      runs++;
    }
  };
  addTearDown(() => debugPrint = original);
  return () => runs;
}

/// 很長、讀任何一個位元組就失敗的位元組清單：證明估大小時不逐一編碼。
final class _HugeBytes with ListMixin<int> {
  _HugeBytes(this.length);

  @override
  int length;

  @override
  int operator [](int index) => throw StateError('不該逐一讀出');

  @override
  void operator []=(int index, int value) => throw UnsupportedError('唯讀');
}

Uint8List _randomBytes(int length) {
  final random = Random(1);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}
