import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_prompt.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_run.dart';

const adsNotice = '【閒話區】今天有雙倍積分，留言即可領取';
const adsMoreNotice = '【閒話區】留言滿五百則，明天多放一章';
const adsPromo = '請記住本站網址 www.reader.example';
const adsProse = '天還亮著，村口的人一盞盞點起燈來，照著遠道而來的客人踏過泥地。';

/// 三本書：兩本同一個書源（閒話區）、一本本地書（網址）。
const sampleAdsBooks = [
  AiShelfAdsBook(
    bookUrl: 'https://a.test/1',
    origin: 'https://a.test',
    name: '夜雨聽書',
    sourceName: '甲站',
    isLocal: false,
    chapters: [
      (url: 'https://a.test/1/1', index: 0, title: '第一章'),
      (url: 'https://a.test/1/8', index: 7, title: '第八章'),
    ],
  ),
  AiShelfAdsBook(
    bookUrl: 'https://a.test/2',
    origin: 'https://a.test',
    name: '山中書鋪',
    sourceName: '甲站',
    isLocal: false,
    chapters: [(url: 'https://a.test/2/3', index: 2, title: '第三章')],
  ),
  AiShelfAdsBook(
    bookUrl: 'local://book.txt',
    origin: 'local',
    name: '舊書稿',
    sourceName: '本地書',
    isLocal: true,
    chapters: [(url: 'local://book.txt#0', index: 0, title: '序')],
  ),
];

/// 每章後面接的正文：廣告占比要和真的章節一樣小，才不會被當成刪太多。
const _rest =
    '他把傘靠在門邊，抖了抖袖口的水，才慢慢往裡走。\n'
    '櫃台後頭堆著半人高的舊書，最上面那本攤開在昨天讀到的地方。\n'
    '掌櫃沒有抬頭，只把油燈往前推了一寸，讓光落在客人手上。\n'
    '外頭的更鼓敲過兩遍，街上再沒有別的腳步聲。';

const sampleAdsTexts = [
  '$adsNotice\n$adsProse\n書鋪的燈剛熄。\n$_rest',
  '窗外的雨聲漸漸小了。\n$adsMoreNotice\n$adsProse\n$_rest',
  '$adsNotice\n掌櫃把門板一塊塊卸下來。\n他抬頭看了看天色。\n$_rest',
  '這是抄在紙背的舊稿。\n$adsPromo\n墨跡已經有些淡了。\n$_rest',
];

/// 記憶體裡的書架：記下挑了哪些、讀了幾次。
class FakeShelfAdsLibrary implements AiShelfAdsLibrary {
  FakeShelfAdsLibrary({
    this.books = sampleAdsBooks,
    this.texts = sampleAdsTexts,
    this.secrets = const {},
  });

  final List<AiShelfAdsBook> books;
  final List<String> texts;
  final Set<String> secrets;
  final List<List<String>> picks = [];
  final List<int?> reads = [];

  @override
  Future<List<AiShelfAdsBook>> pick(
    List<String> bookUrls,
    CancelToken cancelToken,
  ) async {
    picks.add(bookUrls);
    return books;
  }

  @override
  Future<AiShelfAdsSample> read(
    List<AiShelfAdsBook> books,
    CancelToken cancelToken, {
    int? chineseConvertType,
    void Function(int done, int total)? onProgress,
  }) async {
    reads.add(chineseConvertType);
    books = [
      for (final item in books)
        if (item.isReference)
          this.books.singleWhere(
            (book) => AiShelfAdsBook.keyOf(book.bookUrl) == item.bookUrl,
          )
        else
          item,
    ];
    var number = 0;
    return AiShelfAdsSample(
      books: books,
      secrets: secrets,
      chapters: [
        for (final (at, book) in books.indexed)
          for (final chapter in book.chapters)
            if (++number <= texts.length)
              (
                number: number,
                book: at,
                index: chapter.index,
                title: chapter.title,
                text: texts[number - 1],
              ),
      ],
    );
  }
}

Map<String, Object?> adsRule(
  String name,
  String pattern, {
  int book = 1,
  String example = adsNotice,
  bool isRegex = true,
  String replacement = '',
}) => {
  'name': name,
  'pattern': pattern,
  'isRegex': isRegex,
  'replacement': replacement,
  'book': book,
  'example': example,
};

/// 刪掉整行閒話區；刪掉整行網址；連正文開頭也比對到的；清空整章的。
final adsNoticeRule = adsRule('移除閒話區', r'(?m)^【閒話區】[^\r\n]*(?:\r?\n|$)');
final adsPromoRule = adsRule(
  '移除網址',
  r'(?m)^請記住本站網址[^\r\n]*(?:\r?\n|$)',
  book: 3,
  example: adsPromo,
);
final adsWideRule = adsRule('較寬的清理', r'(?m)^(?:【閒話區】|天還亮著)[^\r\n]*(?:\r?\n|$)');
final adsWipeRule = adsRule('清空本章', r'(?s)^.+$');

AiReply adsReply(List<Object?> rules) => AiReply(
  content: '',
  toolCalls: [
    AiToolCall(
      id: 'ads',
      name: aiShelfAdsSubmit,
      arguments: jsonEncode({'rules': rules}),
    ),
  ],
  usage: (prompt: 1000, cached: 0, completion: 200, reasoning: 0),
);

/// 收到取消才回來的假 AI 回覆（暫停、結束時正在等 AI）。
Future<AiReply> adsUntilCancelled(CancelToken token) async {
  await token.whenCancel;
  throw DioException.requestCancelled(
    requestOptions: RequestOptions(),
    reason: '已取消',
  );
}

/// 存在記憶體裡的暫停存檔。
class MemoryPausedFile extends PausedWorkFile {
  MemoryPausedFile([this.text]) : super('memory');
  String? text;
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  PausedWorkFile fresh() => MemoryPausedFile();

  @override
  Future<String?> read() async => text;

  @override
  void saveLater(String Function() encode) {
    if (!closed) text = encode();
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closed = true;
    text = null;
  }
}

/// 已經做完（或停在等 AI）的一次找廣告，給量版面與截圖用。
Future<AiShelfAdsRun> startAdsRun(
  Future<AiReply> Function(List<AiMessage> messages, CancelToken token) ask, {
  required Directory logs,
  FakeShelfAdsLibrary? library,
  bool Function(AiShelfAdsRun run)? until,
}) async {
  final run = AiShelfAdsRun(
    AiShelfAdsSession(
      description: '',
      library: library ?? FakeShelfAdsLibrary(),
      ask: ask,
      serviceLabel: 'ai.example · m',
      log: AiRepairLog.shelfAds(description: '測試', directory: () async => logs),
    ),
    progress: MemoryPausedFile(),
    work: BackgroundWork(platform: QuietWorkPlatform()),
  )..start();
  while (!(until?.call(run) ?? run.isFinished)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return run;
}

/// 不跳通知的背景工作。
class QuietWorkPlatform implements BackgroundWorkPlatform {
  @override
  Future<bool> show(BackgroundWorkStatus status) async => true;
  @override
  Future<void> hide() async {}
  @override
  set onAction(void Function(String action)? handler) {}
}
