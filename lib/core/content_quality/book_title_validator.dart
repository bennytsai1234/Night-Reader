// 書名檢查與修復：擋掉搜尋頁暫存字、HTML、網址、誇張標點等壞書名。
//
// 規則刻意分成「可修復」和「仍無效」兩種：能清乾淨的（HTML 編碼、標籤、
// 搜尋前綴、`最新章節` 字尾、重複標點）回傳修好的書名；修不乾淨的就列入
// [BookTitleValidation.blockingIssues]，呼叫端要擋下加入或要求使用者確認。

enum BookTitleIssue {
  empty,
  placeholder,
  searchQuery,
  latestChapterMarker,
  rawHtml,
  htmlEntity,
  url,
  duplicatePunctuation,
  controlChars,
  absurd,
}

class BookTitleValidation {
  const BookTitleValidation({
    required this.original,
    required this.repaired,
    required this.issues,
    required this.blockingIssues,
  });

  final String original;

  /// 清過 HTML 編碼／標籤、搜尋前綴與多餘標點後的書名。
  final String repaired;

  /// 原始字串發現的所有問題（包含已修好的）。
  final Set<BookTitleIssue> issues;

  /// 修完仍存在的問題；非空就代表 [repaired] 不能直接當書名用。
  final Set<BookTitleIssue> blockingIssues;

  bool get isValid => repaired.isNotEmpty && blockingIssues.isEmpty;

  bool get changed => repaired != original.trim();

  bool get needsRepair => issues.isNotEmpty;

  String get reason {
    final shown = blockingIssues.isEmpty ? issues : blockingIssues;
    if (shown.isEmpty) return '';
    return shown.map(_issueText).join('、');
  }

  /// 給使用者看的完整說明，例如「書名無效：搜尋頁暫存文字」。
  String get userReason => isValid ? reason : '書名無效：$reason';

  static String _issueText(BookTitleIssue issue) => switch (issue) {
    BookTitleIssue.empty => '書名是空的',
    BookTitleIssue.placeholder => '書名是搜尋頁的暫存文字，不是書名',
    BookTitleIssue.searchQuery => '書名含搜尋關鍵字前綴',
    BookTitleIssue.latestChapterMarker => '書名含「最新章節」等站點標記',
    BookTitleIssue.rawHtml => '書名含網頁標籤',
    BookTitleIssue.htmlEntity => '書名含 HTML 編碼',
    BookTitleIssue.url => '書名是網址',
    BookTitleIssue.duplicatePunctuation => '書名有重複或過多標點',
    BookTitleIssue.controlChars => '書名含控制字元',
    BookTitleIssue.absurd => '書名過長或內容異常',
  };
}

class BookTitleValidator {
  const BookTitleValidator();

  static const int maxTitleRunes = 60;

  /// 搜尋頁／站內搜尋標題常見樣式，例如「全文检索 关键字：原来我是仙道天骄」。
  static final RegExp _searchQuery = RegExp(
    r'^\s*(?:(?:全文)?(?:[檢检]索|搜索|搜尋|搜寻|查找)\s*'
    r'(?:[關关][鍵键][字詞词]?\s*)?|[關关][鍵键][字詞词]?\s*)[:：]\s*(.+)$',
  );

  static final RegExp _residualSearch = RegExp(
    r'^\s*(?:全文)?(?:[檢检]索|搜索|搜尋|搜寻|查找)\s*'
    r'(?:[關关][鍵键][字詞词]?)?\s*$',
  );

  static final RegExp _latestChapterSuffix = RegExp(
    r'\s*(?:[-_|｜·:：]\s*)?'
    r'(?:最新章[節节](?:列表|目錄|目录|更新)?|章[節节]列表|章[節节]目[錄录]|'
    r'章[節节]更新|全文[閱阅][讀读]|無[彈弹]窗|无弹窗|免費[閱阅][讀读]|'
    r'免费阅读|[在線线][閱阅][讀读])+$',
  );

  static final RegExp _urlOnly = RegExp(
    r'^(?:https?://|www\.)\S+$',
    caseSensitive: false,
  );

  static final RegExp _placeholderOnly = RegExp(
    r'^(?:全文)?(?:[檢检]索|[搜搜]索|搜尋|搜寻|查找|'
    r'[關关][鍵键][字詞词]?|未知|unknown|null|undefined|'
    r'loading|載入中|加载中|無題|无题|[?？.。]+)$',
    caseSensitive: false,
  );

  static final RegExp _htmlTag = RegExp(r'<[^>]*>');
  static final RegExp _controlChars = RegExp(
    r'[\u0000-\u001F\u007F\u200B-\u200D\uFEFF]',
  );
  static final RegExp _whitespace = RegExp(r'\s+');
  static final RegExp _repeatRun = RegExp(r'(.)\1{7,}');
  static final RegExp _entity = RegExp(
    r'&(?:#x([0-9a-fA-F]+)|#(\d+)|([a-zA-Z][a-zA-Z0-9]{1,31}));',
  );
  static final RegExp _unknownEntity = RegExp(
    r'&(?:#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]{1,31});',
  );
  static final RegExp _punctRun = RegExp(
    r'([，。！？、；：,.!?;:~～—…·「」『』（）()【】《》])\1+',
  );
  static final RegExp _edgePunct = RegExp(
    r'^[\s，。！？、；：,.!?;:~～—…·]+|[\s，。！？、；：,.!?;:~～—…·]+$',
  );
  static final RegExp _visibleChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// 驗證並嘗試修復 [raw]。
  BookTitleValidation validate(String? raw) {
    final original = raw ?? '';
    var text = original.trim();
    final issues = <BookTitleIssue>{};

    if (text.isEmpty) {
      return BookTitleValidation(
        original: original,
        repaired: '',
        issues: const {BookTitleIssue.empty},
        blockingIssues: const {BookTitleIssue.empty},
      );
    }

    final decoded = _decodeEntities(text);
    if (decoded != text) {
      issues.add(BookTitleIssue.htmlEntity);
      text = decoded;
    } else if (text.contains('&') && _unknownEntity.hasMatch(text)) {
      issues.add(BookTitleIssue.htmlEntity);
      text = text.replaceAll(_unknownEntity, '');
    }

    final withoutTags = text.replaceAll(_htmlTag, ' ');
    if (withoutTags != text) {
      issues.add(BookTitleIssue.rawHtml);
      text = withoutTags;
    }

    final withoutControls = text
        .replaceAll(_controlChars, ' ')
        .replaceAll(_whitespace, ' ')
        .trim();
    if (withoutControls != text) {
      issues.add(BookTitleIssue.controlChars);
      text = withoutControls;
    }

    // 搜尋頁標題可能有好幾層前綴，最多剝兩層。
    for (var i = 0; i < 2; i++) {
      final match = _searchQuery.firstMatch(text);
      if (match == null) break;
      issues.add(BookTitleIssue.searchQuery);
      text = match.group(1)!.trim();
    }

    if (_urlOnly.hasMatch(text)) {
      issues.add(BookTitleIssue.url);
      text = '';
    }

    final withoutLatest = text.replaceFirst(_latestChapterSuffix, '').trim();
    if (withoutLatest != text) {
      issues.add(BookTitleIssue.latestChapterMarker);
      text = withoutLatest;
    }

    final collapsed = _collapsePunctuation(text);
    if (collapsed != text) {
      issues.add(BookTitleIssue.duplicatePunctuation);
      text = collapsed;
    }

    if (_placeholderOnly.hasMatch(text) || _residualSearch.hasMatch(text)) {
      issues.add(BookTitleIssue.placeholder);
      text = '';
    }

    text = text.trim();

    final blocking = <BookTitleIssue>{};
    for (final issue in issues) {
      if (const {
        BookTitleIssue.empty,
        BookTitleIssue.placeholder,
        BookTitleIssue.url,
        BookTitleIssue.absurd,
      }.contains(issue)) {
        blocking.add(issue);
      }
    }

    if (text.isEmpty) {
      blocking.add(BookTitleIssue.empty);
    } else if (_urlOnly.hasMatch(text)) {
      blocking.add(BookTitleIssue.url);
    } else if (text.runes.length > maxTitleRunes ||
        _repeatRun.hasMatch(text) ||
        !_visibleChar.hasMatch(text) ||
        text.runes.every(
          (r) => _isPunctuationOrSpace(String.fromCharCode(r)),
        )) {
      blocking.add(BookTitleIssue.absurd);
    }

    return BookTitleValidation(
      original: original,
      repaired: text,
      issues: issues,
      blockingIssues: blocking,
    );
  }

  /// 只回傳修復後的書名；原樣有效時回傳去空白後的原字串。
  String clean(String? raw) => validate(raw).repaired;

  bool isValid(String? raw) => validate(raw).isValid;

  String _decodeEntities(String input) {
    return input.replaceAllMapped(_entity, (match) {
      final hex = match.group(1);
      if (hex != null) {
        final code = int.tryParse(hex, radix: 16);
        return code == null ? match.group(0)! : String.fromCharCode(code);
      }
      final dec = match.group(2);
      if (dec != null) {
        final code = int.tryParse(dec);
        return code == null ? match.group(0)! : String.fromCharCode(code);
      }
      final name = match.group(3)!.toLowerCase();
      return switch (name) {
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => "'",
        'nbsp' => ' ',
        'ldquo' => '“',
        'rdquo' => '”',
        'lsquo' => '‘',
        'rsquo' => '’',
        'hellip' => '…',
        'mdash' => '—',
        'ndash' => '–',
        _ => match.group(0)!,
      };
    });
  }

  String _collapsePunctuation(String input) {
    final hadDuplicate = _punctRun.hasMatch(input);
    var text = input.replaceAllMapped(_punctRun, (match) => match.group(1)!);
    if (hadDuplicate) {
      text = text.replaceAll(_edgePunct, '').trim();
    } else {
      text = text.replaceFirst(RegExp(r'^[，。！？、；：,.!?;:~～—…·]+'), '').trim();
    }
    text = text.replaceAll(_whitespace, ' ');
    return text.trim();
  }

  bool _isPunctuationOrSpace(String char) {
    return RegExp(r'[\s\p{P}\p{S}]', unicode: true).hasMatch(char);
  }
}
