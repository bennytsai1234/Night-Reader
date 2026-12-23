import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:night_reader/core/exception/app_exception.dart';

import '../utils/big5.dart';
import '../utils/encoding_detect.dart';
import '../utils/gb18030.dart';

/// [TxtParser.splitChapters] 的結果：章節範圍、用的編碼與「前言」當成的簡介。
typedef TxtSplitResult = ({
  List<Map<String, dynamic>> chapters,
  String charset,
  String? intro,
});

/// TXT 分章：照章名規則把原檔切成章節，章節記檔案裡的位元組範圍（同
/// Legado `TextFile`）。原檔一塊一塊讀、一塊一塊解碼（[chunkBytes]），記憶體
/// 不隨檔案大小長。
class TxtParser {
  TxtParser(this.file, {int? maxBytes, int chunkBytes = defaultChunkBytes})
    : maxBytes = maxBytes ?? maxFileBytes,
      chunkBytes = math.max(chunkBytes, _minChunkBytes);

  final File file;

  /// 這次分章的原檔上限。在背景 isolate 分章時由主 isolate 傳進來：isolate
  /// 讀不到主 isolate 改過的 [debugMaxFileBytes]。
  final int maxBytes;

  /// 一次讀幾個位元組；測試換成幾十位元組，逼出章名、字與換行跨塊的情況。
  final int chunkBytes;

  /// TXT 原檔與 EPUB 轉好的文字檔（同樣照這裡分章）的上限。分章、同步都一塊
  /// 一塊讀，記憶體不隨檔案大小長，所以照量到的最大值約十倍：3000 萬字的
  /// TXT 是 UTF-8 81.3 MiB。EPUB 原檔轉檔時仍整份讀，上限另外是
  /// `LocalBookService.maxWholeFileBytes`。
  static const int defaultMaxFileBytes = 800 * 1024 * 1024;

  /// 測試換成小數字，不必造出上百 MB 的檔；沒設時照
  /// [defaultMaxFileBytes]。
  @visibleForTesting
  static int? debugMaxFileBytes;

  static int get maxFileBytes => debugMaxFileBytes ?? defaultMaxFileBytes;

  /// 超過上限時給讀者看的原因。
  static String get tooLargeMessage => tooLargeMessageFor(maxFileBytes);

  /// 超過 [limit] 時給讀者看的原因。
  static String tooLargeMessageFor(int limit) =>
      '檔案太大（超過 ${limit ~/ (1024 * 1024)} MiB），沒有匯入';

  /// 一次讀進來解碼的大小：4 MiB 解成字串最多約 8 MB。
  static const int defaultChunkBytes = 4 * 1024 * 1024;

  /// 最小的一塊：至少放得下一個完整的字（最長 4 個位元組）再多一些。
  static const int _minChunkBytes = 16;

  /// 一直找不到能切的地方（[_TxtDecoding.cutAt]）時最多接著讀多少，再多就
  /// 照字往後數硬切：只有很長一段沒有換行、又有壞掉的位元組的 GBK、GB18030
  /// 才會走到。
  static const int _maxCarryBytes = 16 * 1024 * 1024;

  /// 分章的版本：分章規則（[tocRules]）或 `_split` 的切法改了就加一，舊書
  /// 開書時會重新分章（`LocalBookService.ensureTxtChapters`）。
  static const int tocVersion = 2;

  /// 一章最多幾字，超過就再切開；EPUB 目錄太粗時也照這個切。
  static const int maxChapterChars = 50000;
  static const int _fallbackChunkChars = 30000;

  /// 挑目錄規則時試檔案前多少位元組（Legado `TextFile.bufferSize`）。
  static const int _tocSampleBytes = 512000;

  /// EPUB 目錄太粗、一章超過 [maxChapterChars] 字時再切用的章名規則
  /// （ADR 0032）。這套切法（[splitEpubChapter]）是 `EpubParser.textVersion`
  /// 2 的一部分：轉好的文字檔不見時會重轉，切出來要和當初一樣，資料庫裡的
  /// 章節與閱讀進度才對得上；要改得一起加 textVersion，並把閱讀位置帶到新
  /// 的章節。
  static final RegExp _epubChapterPattern = RegExp(
    r'^\s*[第][0-9零一二两三四五六七八九十百千万万]+[章回节卷集幕计][ \t]*.*$',
    multiLine: true,
  );

  /// Legado 內建、預設啟用的 TXT 目錄規則（`assets/defaultData/txtTocRule.json`），
  /// 照它的排序。另外打開「目录(古典、轻小说备用)」：它只比「目录」多認
  /// 「回」「话」「场」，Legado 預設關著時「第一回」的古典小說分不出章。
  ///
  /// 比 Legado 多認繁體與全形（L7）：數字收 兩、萬、億、貳、參、陸 與全形
  /// ０–９，章節單位收「節」與「迴」；簡體與半形的寫法照樣認得。
  /// Legado 有兩條要求章名前面有空白或換行，檔案第一行就是章名時認不到，那一
  /// 章變成「前言」；這裡檔案開頭也算。
  static final List<RegExp> tocRules = [
    // 目录(去空白)
    r'(?<=^|[　\s])(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\s{0,4}[\d０-９〇零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+?\s{0,4}(?:章|节(?!课)|節(?!課)|卷|集(?![合和]))).{0,30}$',
    // 目录
    r'^[ 　\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\s{0,4}[\d０-９〇零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+?\s{0,4}(?:章|节(?!课)|節(?!課)|卷|集(?![合和])|部(?![分赛游])|篇(?!张))).{0,30}$',
    // 目录(古典、轻小说备用)
    r'^[ 　\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|第\s{0,4}[\d０-９〇零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+?\s{0,4}(?:章|节(?!课)|節(?!課)|卷|集(?![合和])|部(?![分赛游])|回(?![合来事去])|迴(?![合來来事去])|场(?![和合比电是])|话|篇(?!张))).{0,30}$',
    // 数字 分隔符 标题名称
    r'^[ 　\t]{0,4}[\d０-９]{1,5}[:：,.， 、_—\-].{1,30}$',
    // 大写数字 分隔符 标题名称
    r'^[ 　\t]{0,4}(?:序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|[零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]{1,8}章?)[ 、_—\-].{1,30}$',
    // 正文 标题/序号
    r'^[ 　\t]{0,4}正文[ 　]{1,4}.{0,20}$',
    // Chapter/Section/Part/Episode 序号 标题
    r'^[ 　\t]{0,4}(?:[Cc]hapter|[Ss]ection|[Pp]art|ＰＡＲＴ|[Nn][oO][.、]|[Ee]pisode|(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外)\s{0,4}[\d０-９]{1,4}.{0,30}$',
    // 特殊符号 序号 标题
    r'(?<=^|[\s　])[【〔〖「『〈［\[](?:第|[Cc]hapter)[\d０-９零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]{1,10}[章节節].{0,20}$',
    // 特殊符号 标题(单个)
    r'(?<=[\s　]{0,4})(?:[☆★✦✧].{1,30}|(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外)[ 　]{0,4}$',
    // 章/卷 序号 标题
    r'^[ \t　]{0,4}(?:(?:内容|文章)?简介|文案|前言|序章|楔子|正文(?!完|结)|终章|后记|尾声|番外|[卷章][\d０-９零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]{1,8})[ 　]{0,4}.{0,30}$',
    // 书名 括号 序号
    r'^[一-龥]{1,20}[ 　\t]{0,4}[(（][\d０-９〇零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]{1,8}[)）][ 　\t]{0,4}$',
    // 书名 序号
    r'^[一-龥]{1,20}[ 　\t]{0,4}[\d０-９〇零一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]{1,8}[ 　\t]{0,4}$',
    // 字数分割 分节阅读
    r'(?<=[ 　\t]{0,4})(?:.{0,15}分[页節节章段]阅读[-_ ]|第\s{0,4}[\d０-９零一二两兩三四五六七八九十百千万萬亿億]{1,6}\s{0,4}[页節节]).{0,30}$',
  ].map((rule) => RegExp(rule, multiLine: true)).toList(growable: false);

  Future<void> load() async {}

  /// 分章並傳回每章在檔案裡的位元組範圍。[charset] 給了就照它解碼（讀者在
  /// 「更多」手動指定的編碼）；沒給時照 [EncodingDetect.getEncode] 偵測檔案
  /// 開頭。第一個章名之前有字（「前言」）時，前 500 字是這本書的簡介（同
  /// Legado `TextFile`）。超過 [maxBytes] 的檔不讀，丟
  /// [ResourceLimitException]。
  Future<TxtSplitResult> splitChapters({
    RegExp? customPattern,
    String? charset,
  }) async {
    final length = await file.length();
    if (length > maxBytes) {
      throw ResourceLimitException(tooLargeMessageFor(maxBytes));
    }
    final handle = await file.open();
    try {
      return _splitOpened(
        handle,
        length,
        customPattern: customPattern,
        charset: charset,
      );
    } finally {
      await handle.close();
    }
  }

  TxtSplitResult _splitOpened(
    RandomAccessFile handle,
    int length, {
    RegExp? customPattern,
    String? charset,
  }) {
    final head = _readRange(handle, 0, math.min(length, _tocSampleBytes + 3));
    // 偵測與挑目錄規則都只看開頭：偵測本來就只看前 512KB（`_IcuGuess`）。
    final charsetName = charset ?? EncodingDetect.getEncode(head);
    final bomLength = EncodingDetect.bomLengthFor(head, charsetName);
    final sampleEnd = math.min(head.length, bomLength + _tocSampleBytes);
    final rule =
        customPattern ??
        pickTocRule(
          EncodingDetect.decodeWithCharset(
            Uint8List.sublistView(head, bomLength, sampleEnd),
            charsetName,
          ),
        );
    final decoding = _TxtDecoding(head, charsetName);
    final splitter = _ChapterSplitter(rule);
    for (final piece in _decodedPieces(
      handle,
      decoding,
      0,
      length,
      chunkBytes,
    )) {
      splitter.add(piece);
    }
    splitter.close();

    final spans = splitter.spans;
    final targets = <int>{
      0,
      splitter.length,
      for (final span in spans) ...[span.start, span.end],
    }.toList()..sort();
    final byteOffsets =
        _steppedByteOffsets(
          handle,
          decoding,
          charsetName,
          targets,
          initialByteOffset: bomLength,
          expectedCodeUnits: splitter.length,
          length: length,
          chunkBytes: chunkBytes,
        ) ??
        _encodedByteOffsets(
          handle,
          decoding,
          charsetName,
          targets,
          initialByteOffset: bomLength,
          length: length,
          chunkBytes: chunkBytes,
        );

    final result = <Map<String, dynamic>>[];
    for (final span in spans) {
      final byteStart = byteOffsets[span.start];
      final byteEnd = byteOffsets[span.end];
      if (byteStart == null || byteEnd == null || byteEnd <= byteStart) {
        continue;
      }
      result.add({
        'title': span.title,
        'start': byteStart,
        'end': byteEnd,
        'isVolume': span.isVolume,
      });
    }
    return (chapters: result, charset: charsetName, intro: splitter.intro);
  }

  /// [handle] 裡 `[start, end)` 這段照 [charset] 解出來有幾個字，和整段讀進來
  /// 用 [EncodingDetect.decodeWithCharset] 解的長度一樣（開頭是 BOM 時同樣
  /// 不算）；一塊一塊讀，再長的一章也不整段放進記憶體。
  static int decodedLength(
    RandomAccessFile handle,
    int start,
    int end,
    String charset, {
    int chunkBytes = defaultChunkBytes,
  }) {
    if (end <= start) return 0;
    final decoding = _TxtDecoding(
      _readRange(handle, start, math.min(end, start + 4)),
      charset,
    );
    var count = 0;
    for (final piece in _decodedPieces(
      handle,
      decoding,
      start,
      end,
      math.max(chunkBytes, _minChunkBytes),
    )) {
      count += piece.length;
    }
    return count;
  }

  /// 讀 [handle] 的 `[start, end)`。
  static Uint8List _readRange(RandomAccessFile handle, int start, int end) {
    final bytes = Uint8List(end - start);
    _readInto(handle, start, bytes, 0);
    return bytes;
  }

  /// 從 [position] 讀滿 [buffer] 的 `[from, buffer.length)`；檔案在讀的途中
  /// 變短就丟錯，不拿半份資料分章。
  static void _readInto(
    RandomAccessFile handle,
    int position,
    Uint8List buffer,
    int from,
  ) {
    handle.setPositionSync(position);
    var filled = from;
    while (filled < buffer.length) {
      final read = handle.readIntoSync(buffer, filled);
      if (read <= 0) {
        throw FileSystemException('原檔在讀的途中變短了', handle.path);
      }
      filled += read;
    }
  }

  /// `[start, end)` 解碼後的字，一塊一塊給；接起來和整段一起解
  /// （[EncodingDetect.decodeWithCharset]）一樣。第一塊照整段的解法（開頭的
  /// BOM 照樣跳過），之後每塊開頭的 BOM 位元組是正文裡的字，照字留著。
  static Iterable<String> _decodedPieces(
    RandomAccessFile handle,
    _TxtDecoding decoding,
    int start,
    int end,
    int chunkBytes,
  ) sync* {
    var first = true;
    for (final chunk in _chunks(handle, start, end, decoding, chunkBytes)) {
      yield EncodingDetect.decodeWithCharset(
        chunk,
        decoding.charset,
        stripBom: first,
      );
      first = false;
    }
  }

  /// `[start, end)` 一塊一塊讀，每塊約 [chunkBytes]；不是最後一塊時切在完整
  /// 的字之後（[_TxtDecoding.cutAt]），切剩的位元組接到下一塊前面。
  static Iterable<Uint8List> _chunks(
    RandomAccessFile handle,
    int start,
    int end,
    _TxtDecoding decoding,
    int chunkBytes,
  ) sync* {
    var position = start;
    var carry = Uint8List(0);
    while (position < end) {
      final want = math.min(chunkBytes, end - position);
      final buffer = Uint8List(carry.length + want)
        ..setRange(0, carry.length, carry);
      _readInto(handle, position, buffer, carry.length);
      position += want;
      if (position >= end) {
        yield buffer;
        return;
      }
      var cut = decoding.cutAt(buffer);
      if (cut == 0 && buffer.length > _maxCarryBytes) {
        cut = decoding.lastWholeChar(buffer);
      }
      if (cut > 0) yield Uint8List.sublistView(buffer, 0, cut);
      carry = Uint8List.sublistView(buffer, cut);
    }
    if (carry.isNotEmpty) yield carry;
  }

  /// 章節的字位置換成檔案的位元組位置：照編碼一個字一個字往後數。數出來的
  /// 字數和解碼的對不上（有壞掉的位元組，例如 GBK 孤立的開頭位元組）、或
  /// 不是數得了的編碼時傳回 null，整份改用 [_encodedByteOffsets]。
  static Map<int, int>? _steppedByteOffsets(
    RandomAccessFile handle,
    _TxtDecoding decoding,
    String charsetName,
    List<int> targets, {
    required int initialByteOffset,
    required int expectedCodeUnits,
    required int length,
    required int chunkBytes,
  }) {
    final normalized = charsetName.toUpperCase().replaceAll('_', '-');
    final step = _CharStep.of(normalized);
    if (step == null) return null;
    if (targets.any((offset) => offset < 0 || offset > expectedCodeUnits)) {
      return null;
    }
    final wanted = targets.toSet();
    final offsets = <int, int>{};
    var codeUnits = 0;
    var index = initialByteOffset;
    if (wanted.contains(0)) offsets[0] = initialByteOffset;
    // 和解碼用同樣的塊：塊都切在一個字的結尾，每塊各自數和整份一起數一樣。
    var chunkStart = 0;
    for (final chunk in _chunks(handle, 0, length, decoding, chunkBytes)) {
      var i = index - chunkStart;
      chunkStart += chunk.length;
      while (i < chunk.length) {
        final (:byteLength, codeUnits: produced) = step(chunk, i);
        i += byteLength;
        index += byteLength;
        for (var unit = 0; unit < produced; unit++) {
          codeUnits += 1;
          if (wanted.contains(codeUnits)) offsets[codeUnits] = index;
        }
      }
    }
    if (codeUnits != expectedCodeUnits || offsets.length != wanted.length) {
      return null;
    }
    return offsets;
  }

  /// [_steppedByteOffsets] 數不了時：把每兩個位置之間的字照 [charsetName]
  /// 編回位元組、加總長度（再讀一次原檔、一塊一塊解）。
  static Map<int, int> _encodedByteOffsets(
    RandomAccessFile handle,
    _TxtDecoding decoding,
    String charsetName,
    List<int> targets, {
    required int initialByteOffset,
    required int length,
    required int chunkBytes,
  }) {
    final offsets = <int, int>{};
    var next = 0;
    var currentChar = 0;
    var currentByte = initialByteOffset;
    var pieceStart = 0;
    for (final piece in _decodedPieces(
      handle,
      decoding,
      0,
      length,
      chunkBytes,
    )) {
      if (next >= targets.length) break;
      final pieceEnd = pieceStart + piece.length;
      while (next < targets.length && targets[next] <= pieceEnd) {
        final target = targets[next++];
        if (target > currentChar) {
          currentByte += EncodingDetect.encodeWithCharset(
            piece.substring(currentChar - pieceStart, target - pieceStart),
            charsetName,
          ).length;
          currentChar = target;
        }
        offsets[target] = currentByte;
      }
      if (next < targets.length && pieceEnd > currentChar) {
        currentByte += EncodingDetect.encodeWithCharset(
          piece.substring(currentChar - pieceStart),
          charsetName,
        ).length;
        currentChar = pieceEnd;
      }
      pieceStart = pieceEnd;
    }
    for (; next < targets.length; next++) {
      offsets[targets[next]] = currentByte;
    }
    return offsets;
  }

  /// 照 Legado 從 [tocRules] 挑一條（`TextFile.getTocRule`）：拿 [sample]
  /// （TXT 是檔案前 512KB）試每一條，數對到幾處（離上一處不到 1000 字的不算），
  /// 挑最多的；一樣多時挑排在前面的。一處都對不到時傳回 null。
  static RegExp? pickTocRule(String sample) {
    RegExp? picked;
    var most = 1;
    for (final rule in tocRules.reversed) {
      var count = 0;
      var last = 0;
      for (final match in rule.allMatches(sample)) {
        if (last == 0 || match.start - last > 1000) {
          count += 1;
          last = match.end;
        }
      }
      if (count >= most) {
        most = count;
        picked = rule;
      }
    }
    return picked;
  }

  /// 依章名規則切開 [content]，範圍以 UTF-16 code unit 計；沒給 [pattern]
  /// 時拿整段照 [pickTocRule] 挑一條。
  ///
  /// 第一個章名之前有字時叫 [leadTitle]，只有空白時併進第一章；整段都沒有
  /// 章名時叫 [untitledTitle]。章名後面直接接下一個章名的（只有一行卷名）
  /// 標成分卷（[isVolume]，同 Legado）。太長的章再切成「章名 (1)」「章名 (2)」
  /// …：有章名的每段 [maxChapterChars] 字，沒有章名的每段 3 萬字，切點
  /// 往後找到換行（[_chunkEnd]）。
  static List<({String title, int start, int end, bool isVolume})> splitText(
    String content, {
    RegExp? pattern,
  }) => _split(content, pattern ?? pickTocRule(content));

  static List<({String title, int start, int end, bool isVolume})> _split(
    String content,
    RegExp? rule,
  ) {
    const leadTitle = '前言';
    const untitledTitle = '正文';
    final result = <({String title, int start, int end, bool isVolume})>[];
    final matches = rule == null
        ? const <RegExpMatch>[]
        : rule.allMatches(content).toList();
    if (matches.isEmpty) {
      // 只有空白：沒有可讀的內容，分不出章。
      if (content.trim().isEmpty) return result;
      _appendChunks(
        result,
        content,
        untitledTitle,
        0,
        content.length,
        _fallbackChunkChars,
      );
      return result;
    }

    final leadBlank = content.substring(0, matches.first.start).trim().isEmpty;
    if (matches.first.start > 0 && !leadBlank) {
      _appendChunks(
        result,
        content,
        leadTitle,
        0,
        matches.first.start,
        _fallbackChunkChars,
      );
    }
    for (var i = 0; i < matches.length; i++) {
      final start = i == 0 && leadBlank ? 0 : matches[i].start;
      final end = i + 1 < matches.length
          ? matches[i + 1].start
          : content.length;
      final title = matches[i].group(0)?.trim() ?? '第 ${i + 1} 章';
      if (content.substring(matches[i].end, end).trim().isEmpty) {
        result.add((title: title, start: start, end: end, isVolume: true));
        continue;
      }
      _appendChunks(result, content, title, start, end, maxChapterChars);
    }
    return result;
  }

  /// EPUB 一章太長時照 [_epubChapterPattern] 再切（ADR 0032）：第一個章名
  /// 之前的字叫 [title]，每段 [maxChapterChars] 字、沒有章名時 3 萬字，照字數
  /// 切、不找換行。切法固定，見 [_epubChapterPattern]。
  static List<({String title, int start, int end})> splitEpubChapter(
    String content,
    String title,
  ) {
    final result = <({String title, int start, int end, bool isVolume})>[];
    final matches = _epubChapterPattern.allMatches(content).toList();
    if (matches.isEmpty) {
      _appendChunks(
        result,
        content,
        title,
        0,
        content.length,
        _fallbackChunkChars,
        atLineBreak: false,
      );
    } else {
      if (matches.first.start > 0) {
        _appendChunks(
          result,
          content,
          title,
          0,
          matches.first.start,
          _fallbackChunkChars,
          atLineBreak: false,
        );
      }
      for (var i = 0; i < matches.length; i++) {
        _appendChunks(
          result,
          content,
          matches[i].group(0)?.trim() ?? '第 ${i + 1} 章',
          matches[i].start,
          i + 1 < matches.length ? matches[i + 1].start : content.length,
          maxChapterChars,
          atLineBreak: false,
        );
      }
    }
    return [
      for (final span in result)
        (title: span.title, start: span.start, end: span.end),
    ];
  }

  static ({int byteLength, int codeUnits}) _utf8UnitAt(
    Uint8List bytes,
    int index,
  ) {
    final first = bytes[index];
    if (first <= 0x7F) {
      return (byteLength: 1, codeUnits: 1);
    }

    if (first >= 0xC2 && first <= 0xDF) {
      if (_isUtf8Continuation(bytes, index + 1)) {
        return (byteLength: 2, codeUnits: 1);
      }
      return (byteLength: 1, codeUnits: 1);
    }

    if (first >= 0xE0 && first <= 0xEF) {
      if (!_isValidUtf8SecondByte(bytes, index, first)) {
        return (byteLength: 1, codeUnits: 1);
      }
      if (_isUtf8Continuation(bytes, index + 2)) {
        return (byteLength: 3, codeUnits: 1);
      }
      return (byteLength: 2, codeUnits: 1);
    }

    if (first >= 0xF0 && first <= 0xF4) {
      if (!_isValidUtf8SecondByte(bytes, index, first)) {
        return (byteLength: 1, codeUnits: 1);
      }
      if (!_isUtf8Continuation(bytes, index + 2)) {
        return (byteLength: 2, codeUnits: 1);
      }
      if (_isUtf8Continuation(bytes, index + 3)) {
        return (byteLength: 4, codeUnits: 2);
      }
      return (byteLength: 3, codeUnits: 1);
    }

    return (byteLength: 1, codeUnits: 1);
  }

  static bool _isValidUtf8SecondByte(Uint8List bytes, int index, int first) {
    if (index + 1 >= bytes.length) return false;
    final second = bytes[index + 1];
    if (first == 0xE0) return second >= 0xA0 && second <= 0xBF;
    if (first == 0xED) return second >= 0x80 && second <= 0x9F;
    if (first == 0xF0) return second >= 0x90 && second <= 0xBF;
    if (first == 0xF4) return second >= 0x80 && second <= 0x8F;
    return second >= 0x80 && second <= 0xBF;
  }

  static bool _isUtf8Continuation(Uint8List bytes, int index) {
    return index < bytes.length && bytes[index] >= 0x80 && bytes[index] <= 0xBF;
  }

  static void _appendChunks(
    List<({String title, int start, int end, bool isVolume})> result,
    String content,
    String titleBase,
    int charStart,
    int charEnd,
    int chunkChars, {
    bool atLineBreak = true,
  }) {
    if (charEnd <= charStart) return;
    final needsSuffix = charEnd - charStart > chunkChars;
    var part = 0;
    var currentChar = charStart;
    while (currentChar < charEnd) {
      part += 1;
      final nextChar = currentChar + chunkChars >= charEnd
          ? charEnd
          : _chunkEnd(
              content,
              currentChar + chunkChars,
              charEnd,
              atLineBreak ? chunkChars : 0,
            );
      result.add((
        title: needsSuffix ? '$titleBase ($part)' : titleBase,
        start: currentChar,
        end: nextChar,
        isVolume: false,
      ));
      currentChar = nextChar;
    }
  }

  /// 切點從 [from] 往後找到換行，切在換行之後，下一塊從一段的開頭開始
  /// （同 Legado `TextFile.analyze`）。往後 [window] 字內都沒有換行（整本
  /// 沒有分段的檔；[window] 是 0 時不找）就切在 [from]，只避開把一個字
  /// 切成兩半；過了 [limit] 就到 [limit]。
  static int _chunkEnd(String text, int from, int limit, int window) {
    final bound = from + window < limit ? from + window : limit;
    for (var i = from; i < bound; i += 1) {
      if (text.codeUnitAt(i) == 0x0A) return i + 1 >= limit ? limit : i + 1;
    }
    final previous = text.codeUnitAt(from - 1);
    final next = text.codeUnitAt(from);
    final splitsSurrogatePair =
        previous >= 0xD800 &&
        previous <= 0xDBFF &&
        next >= 0xDC00 &&
        next <= 0xDFFF;
    return splitsSurrogatePair ? from + 1 : from;
  }
}

/// 照編碼一個字一個字往後數：從第 [index] 個位元組開始的字佔幾個位元組、
/// 解出幾個 UTF-16 碼元。和解碼器分字的方式一樣，章節位置才對得上。
typedef _StepAt = ({int byteLength, int codeUnits}) Function(
  Uint8List bytes,
  int index,
);

abstract final class _CharStep {
  /// [normalized]（大寫、底線換成連字號）數得了時的步法；數不了是 null。
  static _StepAt? of(String normalized) {
    if (normalized == 'UTF-16LE' ||
        normalized == 'UTF16LE' ||
        normalized == 'UTF-16BE' ||
        normalized == 'UTF16BE' ||
        normalized == 'UTF-16' ||
        normalized == 'UTF16' ||
        normalized == 'UNICODE') {
      return utf16;
    }
    if (normalized == 'UTF-8' || normalized == 'UTF8') return utf8;
    if (Big5.names.contains(normalized)) return big5;
    if (normalized == 'GBK' || normalized == 'GB2312') return gbk;
    if (normalized == 'GB18030') return gb18030;
    return null;
  }

  static ({int byteLength, int codeUnits}) utf16(Uint8List bytes, int index) =>
      index + 1 < bytes.length
      ? (byteLength: 2, codeUnits: 1)
      : (byteLength: bytes.length - index, codeUnits: 1);

  static ({int byteLength, int codeUnits}) utf8(Uint8List bytes, int index) =>
      TxtParser._utf8UnitAt(bytes, index);

  static ({int byteLength, int codeUnits}) big5(Uint8List bytes, int index) =>
      (byteLength: Big5.byteLengthAt(bytes, index), codeUnits: 1);

  static ({int byteLength, int codeUnits}) gbk(Uint8List bytes, int index) =>
      bytes[index] <= 0x7F || index + 1 >= bytes.length
      ? (byteLength: 1, codeUnits: 1)
      : (byteLength: 2, codeUnits: 1);

  static ({int byteLength, int codeUnits}) gb18030(Uint8List bytes, int index) {
    final first = bytes[index];
    if (first <= 0x7F || index + 1 >= bytes.length) {
      return (byteLength: 1, codeUnits: 1);
    }
    // 四位元組的字：0x90 以後是補充平面（emoji 這類），佔兩個 UTF-16。
    if (Gb18030.isFourByteAt(bytes, index)) {
      return (byteLength: 4, codeUnits: first >= 0x90 ? 2 : 1);
    }
    return (byteLength: 2, codeUnits: 1);
  }
}

/// 一塊一塊解同一段 TXT 時怎麼解：每塊用什麼名字解（[charset]，只寫 UTF-16
/// 時已照開頭的 BOM 換成大端或小端，同整段一起解），與每塊切在哪裡
/// （[cutAt]）。
class _TxtDecoding {
  factory _TxtDecoding(Uint8List head, String charset) {
    final name = charset.trim().toUpperCase().replaceAll('_', '-');
    final littleBom = head.length >= 2 && head[0] == 0xFF && head[1] == 0xFE;
    if (name == 'UTF-16LE' || name == 'UTF16LE') {
      return _TxtDecoding._('UTF-16LE', null, little: true);
    }
    if (name == 'UTF-16BE' || name == 'UTF16BE') {
      return _TxtDecoding._('UTF-16BE', null, little: false);
    }
    if (name == 'UTF-16' || name == 'UTF16' || name == 'UNICODE') {
      return littleBom
          ? _TxtDecoding._('UTF-16LE', null, little: true)
          : _TxtDecoding._('UTF-16BE', null, little: false);
    }
    if (name == 'GB18030') {
      return _TxtDecoding._(
        charset,
        _CharStep.gb18030,
        single: 0x30,
        gb: true,
        fourByte: true,
      );
    }
    if (name == 'GBK' || name == 'GB2312') {
      return _TxtDecoding._(charset, _CharStep.gbk, single: 0x40, gb: true);
    }
    if (Big5.names.contains(name)) {
      return _TxtDecoding._(charset, _CharStep.big5, single: 0x30);
    }
    // UTF-8，以及解碼器不認得、照 UTF-8 解的名字。
    return _TxtDecoding._(charset, _CharStep.utf8, single: 0x80);
  }

  _TxtDecoding._(
    this.charset,
    this._step, {
    this.little = false,
    this.single = 0,
    this.gb = false,
    this.fourByte = false,
  });

  /// 每塊解碼用的編碼名字。
  final String charset;

  /// 照字往後數的步法；UTF-16 是 null（兩個位元組一個碼元）。
  final _StepAt? _step;

  /// UTF-16 是小端序。
  final bool little;

  /// 比它小的位元組之後一定是一個字的結尾：UTF-8 是 0x80；GBK 的第二個
  /// 位元組最小 0x40；GB18030 四位元組字的第二、四個位元組最小 0x30；Big5
  /// 照 0x30。
  final int single;

  /// GBK 或 GB18030：解碼器遇到壞掉的位元組時怎麼分字，要看從哪裡開始解
  /// （`EncodingDetect.decodeGbk` 挑孤立的開頭位元組、fast_gbk 把任何非 ASCII
  /// 位元組和下一個配成一對，兩邊的對法會錯開），所以照字往後數只數到第一個
  /// 壞掉的字之前。
  final bool gb;

  /// GB18030：有四位元組的字。
  final bool fourByte;

  /// [bytes] 不是最後一塊時切在哪裡，切點之前的位元組各自解碼、和接著下一塊
  /// 一起解一樣：最後一個換行之後；整塊沒有換行時切在最後一個自成一字的位
  /// 元組之後，再沒有就照字往後數，退到最後一個完整的字。UTF-16 對齊兩個
  /// 位元組，不拆開代理對。傳回 0 時這塊還分不出來，要接著下一塊看。
  int cutAt(Uint8List bytes) {
    final step = _step;
    if (step == null) {
      int unitAt(int i) => little
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1];
      final even = bytes.length & ~1;
      for (var i = even - 2; i >= 0; i -= 2) {
        if (unitAt(i) == 0x0A) return i + 2;
      }
      if (even >= 2) {
        final last = unitAt(even - 2);
        if (last >= 0xD800 && last <= 0xDBFF) return even - 2;
      }
      return even;
    }
    final newline = bytes.lastIndexOf(0x0A);
    if (newline >= 0) return newline + 1;
    for (var i = bytes.length - 1; i >= 0; i--) {
      if (bytes[i] < single) return i + 1;
    }
    if (gb) return _lastWellFormedChar(bytes);
    return lastWholeChar(bytes);
  }

  /// 照字往後數，退到最後一個完整的字：最後幾個位元組不一定湊成完整的字，
  /// 只數後面還有 4 個位元組可看的。
  int lastWholeChar(Uint8List bytes) {
    final step = _step;
    if (step == null) return cutAt(bytes);
    var i = 0;
    while (i + 4 <= bytes.length) {
      i += step(bytes, i).byteLength;
    }
    return i;
  }

  /// GBK、GB18030 照字往後數，停在第一個壞掉的字（開頭位元組後面接的不是
  /// 合法的第二個位元組、0x80、0xFF、GB18030 不成四位元組的數字）之前：
  /// 在那之前每種分法都對齊，切開各自解和一起解一樣。
  int _lastWellFormedChar(Uint8List bytes) {
    var i = 0;
    while (i + 4 <= bytes.length) {
      final first = bytes[i];
      if (first < 0x80) {
        i += 1;
        continue;
      }
      if (first < 0x81 || first > 0xFE) break;
      if (fourByte && Gb18030.isFourByteAt(bytes, i)) {
        i += 4;
        continue;
      }
      final second = bytes[i + 1];
      final digit = second >= 0x30 && second <= 0x39;
      if (second < 0x40 ||
          second > 0xFE ||
          second == 0x7F ||
          (fourByte && digit)) {
        break;
      }
      i += 2;
    }
    return i;
  }
}

/// 一塊一塊收解好的字，切出和整份一起切（`TxtParser._split`）一樣的章節：
/// 範圍以整份的 UTF-16 碼元計。只留還用得到的一小段字：找章名時往前看的
/// 一點、還沒確定的那一刀附近；章名、切點與簡介確定了就記下。
class _ChapterSplitter {
  _ChapterSplitter(this.rule);

  /// 章名規則；null 時整份照字數切。
  final RegExp? rule;

  /// 一個章名最多幾個字：離收到的字尾超過這麼遠才開始的章名，後面的字不會
  /// 再改變它（內建規則的章名不超過幾十字，跨行也只到幾行）。
  static const int _matchSpan = 4096;

  /// 找章名時往前多看幾個字：規則的 lookbehind 與 `^` 要看前一個字。
  static const int _lookBehind = 64;

  String _text = '';
  int _textStart = 0;
  int get length => _textStart + _text.length;

  /// 下一次找章名從哪裡開始（前一個章名之後）。
  int _scanFrom = 0;

  /// 處理到哪裡：之前的字已經算進空白、簡介與切點。
  int _pos = 0;

  int _matchCount = 0;

  final List<({String title, int start, int end, bool isVolume})> spans = [];

  /// 現在這一段的章名；null 時還在第一個章名之前。
  String? _title;
  int _start = 0;

  /// 章名結束的位置，之後的字全是空白就是分卷。
  int _titleEnd = 0;

  /// [_titleEnd]（第一個章名之前是 0）到 [_pos] 全是空白。
  bool _blank = true;

  /// 現在這一段的切法；第一個章名之前是「前言」（或整份沒有章名時的
  /// 「正文」）的切法。
  _Cutter _cutter = _Cutter(0, TxtParser._fallbackChunkChars);

  /// 第一個章名之前全是空白時，空白併進第一章，照章的字數從頭切。
  _Cutter? _mergedCutter = _Cutter(0, TxtParser.maxChapterChars);

  /// 第一個章名之前的字（去掉開頭空白）的前 500 字。
  final StringBuffer _intro = StringBuffer();
  bool _introStarted = false;

  /// 前 500 字之後還有不是空白的字。
  bool _introMore = false;

  /// 「前言」當成的簡介；沒有章名或前面只有空白時是 null。
  String? intro;

  void add(String piece) {
    _text = _text + piece;
    _scan(last: false);
    _forget();
  }

  void close() {
    _scan(last: true);
    final end = length;
    if (_title == null) {
      // 整份沒有章名又只有空白（空檔、只有 BOM 或換行）：沒有可讀的內容，
      // 不切出一章空白的「正文」，呼叫端照分不出章處理。
      if (!_blank) _emit('正文', _cutter, end);
    } else {
      _closeChapter(end);
    }
  }

  /// 找新收到的字裡確定的章名，處理到確定的地方。
  void _scan({required bool last}) {
    final end = length;
    final rule = this.rule;
    if (rule == null) {
      _advance(end);
      return;
    }
    final limit = last ? end : end - _matchSpan;
    if (last || limit > _scanFrom) {
      for (final match in rule.allMatches(_text, _scanFrom - _textStart)) {
        final start = match.start + _textStart;
        if (!last && start >= limit) break;
        final matchEnd = match.end + _textStart;
        _advance(start);
        _startChapter(
          match.group(0)?.trim() ?? '第 ${_matchCount + 1} 章',
          start,
          matchEnd,
        );
        // 空的比對（自訂規則才有）之後從下一個字找，同 allMatches。
        _scanFrom = matchEnd == start ? matchEnd + 1 : matchEnd;
      }
      if (!last && limit > _scanFrom) _scanFrom = limit;
    }
    _advance(last ? end : _scanFrom);
  }

  /// 處理到 [to]：記空白、簡介，切能確定的刀。[to] 之前不會再有新的章名。
  void _advance(int to) {
    if (to <= _pos) return;
    if (_title == null) {
      if (_blank && !_isBlank(_pos, to)) {
        _blank = false;
        _mergedCutter = null;
      }
      _collectIntro(_pos, to);
      _mergedCutter?.advance(this, to);
    } else if (_blank) {
      final from = math.max(_pos, _titleEnd);
      if (from < to && !_isBlank(from, to)) _blank = false;
    }
    _cutter.advance(this, to);
    _pos = to;
  }

  void _startChapter(String title, int start, int titleEnd) {
    _Cutter cutter;
    if (_title == null) {
      if (start > 0 && !_blank) {
        _emit('前言', _cutter, start);
        intro = _introMore ? _intro.toString() : _intro.toString().trimRight();
        cutter = _Cutter(start, TxtParser.maxChapterChars);
      } else {
        // 第一個章名之前只有空白：併進第一章。
        cutter = _mergedCutter ?? _Cutter(0, TxtParser.maxChapterChars);
        start = 0;
      }
    } else {
      _closeChapter(start);
      cutter = _Cutter(start, TxtParser.maxChapterChars);
    }
    _matchCount += 1;
    _title = title;
    _start = start;
    _titleEnd = titleEnd;
    _blank = true;
    _cutter = cutter;
    _mergedCutter = null;
  }

  /// 這一章到 [end] 為止：章名後面只有空白的是分卷，整段一筆；其他照字數切。
  void _closeChapter(int end) {
    final title = _title!;
    if (_blank) {
      spans.add((title: title, start: _start, end: end, isVolume: true));
      return;
    }
    _emit(title, _cutter, end);
  }

  /// 照 [cutter] 的切點把到 [end] 為止的這一段記下；切成好幾段時章名加上
  /// 「 (1)」「 (2)」…。
  void _emit(String title, _Cutter cutter, int end) {
    if (end <= cutter.start) return;
    final ends = cutter.finish(this, end);
    final suffix = end - cutter.start > cutter.chunkChars;
    var start = cutter.start;
    for (final (i, pieceEnd) in ends.indexed) {
      spans.add((
        title: suffix ? '$title (${i + 1})' : title,
        start: start,
        end: pieceEnd,
        isVolume: false,
      ));
      start = pieceEnd;
    }
  }

  /// 第一個章名之前的字：去掉開頭空白後留前 500 字，再看後面還有沒有字。
  void _collectIntro(int from, int to) {
    if (_introMore) return;
    var i = from;
    if (!_introStarted) {
      i = _firstNonBlank(from, to);
      if (i >= to) return;
      _introStarted = true;
    }
    final room = 500 - _intro.length;
    if (room > 0) {
      final take = math.min(room, to - i);
      _intro.write(_text.substring(i - _textStart, i + take - _textStart));
      i += take;
    }
    if (i < to && !_isBlank(i, to)) _introMore = true;
  }

  /// 每次看一小段，空白照 [String.trim] 的認定。
  static const int _blankWindow = 256;

  bool _isBlank(int from, int to) => _firstNonBlank(from, to) >= to;

  int _firstNonBlank(int from, int to) {
    for (var i = from; i < to; i += _blankWindow) {
      final end = math.min(i + _blankWindow, to);
      final window = _text.substring(i - _textStart, end - _textStart);
      final rest = window.trimLeft();
      if (rest.isNotEmpty) return i + window.length - rest.length;
    }
    return to;
  }

  int codeUnitAt(int position) => _text.codeUnitAt(position - _textStart);

  /// 丟掉之後用不到的字。
  void _forget() {
    var keep = math.min(_pos, _scanFrom - _lookBehind);
    keep = math.min(keep, _cutter.keepFrom);
    final merged = _mergedCutter;
    if (merged != null) keep = math.min(keep, merged.keepFrom);
    if (keep <= _textStart) return;
    _text = _text.substring(keep - _textStart);
    _textStart = keep;
  }
}

/// 一段（「前言」、一章或沒有章名的整份）照字數切的切點，同
/// `TxtParser._appendChunks`：每 [chunkChars] 字一刀，往後找到換行切在換行
/// 之後（`TxtParser._chunkEnd`）。段尾還不知道時，先切已經確定的刀。
class _Cutter {
  _Cutter(this.start, this.chunkChars) : _current = start;

  final int start;
  final int chunkChars;

  /// 最後一刀的位置（還沒切時是 [start]）。
  int _current;

  /// 這一刀往後找換行已經找到哪裡。
  int _searched = 0;

  final List<int> _ends = [];

  /// 下一刀要看的字從這裡開始（切點前一個字用來避開拆開代理對）。
  int get keepFrom => _current + chunkChars - 1;

  /// 段尾還不知道、只知道不早於 [horizon] 時，切能確定的刀。
  void advance(_ChapterSplitter text, int horizon) {
    while (true) {
      final from = _current + chunkChars;
      if (horizon <= from) return;
      final bound = math.min(from + chunkChars, horizon);
      final newline = _findNewline(text, from, bound);
      if (newline >= 0) {
        _cut(newline + 1);
      } else if (horizon >= from + chunkChars) {
        _cut(_splitPoint(text, from));
      } else {
        return;
      }
    }
  }

  /// 段尾是 [end]：切完剩下的，傳回每一塊的結尾。
  List<int> finish(_ChapterSplitter text, int end) {
    while (_current < end) {
      final from = _current + chunkChars;
      if (from >= end) {
        _cut(end);
        break;
      }
      final bound = math.min(from + chunkChars, end);
      final newline = _findNewline(text, from, bound);
      _cut(newline >= 0 ? newline + 1 : _splitPoint(text, from));
    }
    return _ends;
  }

  void _cut(int position) {
    _ends.add(position);
    _current = position;
    _searched = 0;
  }

  int _findNewline(_ChapterSplitter text, int from, int bound) {
    for (var i = math.max(from, _searched); i < bound; i += 1) {
      if (text.codeUnitAt(i) == 0x0A) return i;
    }
    _searched = math.max(_searched, bound);
    return -1;
  }

  /// 往後都沒有換行：切在 [from]，只避開把一個字（代理對）切成兩半。
  static int _splitPoint(_ChapterSplitter text, int from) {
    final previous = text.codeUnitAt(from - 1);
    final next = text.codeUnitAt(from);
    final splitsSurrogatePair =
        previous >= 0xD800 &&
        previous <= 0xDBFF &&
        next >= 0xDC00 &&
        next <= 0xDFFF;
    return splitsSurrogatePair ? from + 1 : from;
  }
}
