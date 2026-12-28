/// 正文與 App 介面可選的字型（ADR 0045）。
///
/// 正文可跟隨 App，也能另選。下載的字型固定版本，匯入的用內容識別，
/// 偏好設定與同步不記檔名、手機路徑或字型檔本身。
final class AppFont {
  static const followApp = AppFont._('app', '跟隨 App', null);
  static const system = AppFont._('system', '跟隨手機', null);
  static const notoSansTc = AppFont._(
    'notoSansTc',
    '思源黑體',
    AppFontFile(
      family: 'NightReaderNotoSansTC',
      fileName: 'NotoSansCJKtc-Regular.otf',
      // 與夜讀的臺灣標點同一版，手機更換字型後仍可選回繁中黑體。
      url:
          'https://raw.githubusercontent.com/notofonts/noto-cjk/Sans2.004/'
          'Sans/OTF/TraditionalChinese/NotoSansCJKtc-Regular.otf',
      bytes: 16435884,
      sha256:
          'dce08bd4fd91aa8aa76ed8fea4b694c2dfb8550f67871e326843212ddbeb88b4',
    ),
  );
  static const notoSerifTc = AppFont._(
    'notoSerifTc',
    '思源宋體',
    AppFontFile(
      family: 'NightReaderNotoSerifTC',
      fileName: 'NotoSerifTC-Regular.otf',
      // Noto Serif CJK 2.003 的繁中子集（SubsetOTF/TC），比完整版小三分之二；
      // 子集外的罕見字由系統字型補上。
      url:
          'https://raw.githubusercontent.com/notofonts/noto-cjk/Serif2.003/'
          'Serif/SubsetOTF/TC/NotoSerifTC-Regular.otf',
      bytes: 7936104,
      sha256:
          '63515eb0622d589a2f4062e8757c598b3da3bffd053f69abd181c210158ef10c',
    ),
  );
  static const wenkaiTc = AppFont._(
    'wenkaiTc',
    '霞鶩文楷',
    AppFontFile(
      family: 'NightReaderWenKaiTC',
      fileName: 'LXGWWenKaiTC-Regular.ttf',
      url:
          'https://raw.githubusercontent.com/lxgw/LxgwWenkaiTC/v1.530/'
          'fonts/TTF/LXGWWenKaiTC-Regular.ttf',
      bytes: 15341148,
      sha256:
          '6662480a3f95b4a90c80b189c679617a48adce3a505118a6af63ce5a482b83fa',
    ),
  );

  static const values = [system, notoSansTc, notoSerifTc, wenkaiTc];

  const AppFont._(this.id, this.label, this.file);

  AppFont.imported(String digest) : this._('local-$digest', '匯入的字型', null);

  bool get isImported => id.startsWith('local-');

  @override
  bool operator ==(Object other) => other is AppFont && id == other.id;

  @override
  int get hashCode => id.hashCode;

  /// 存進偏好設定的值，不得更改。
  final String id;
  final String label;

  /// 只有 App 提供下載的字型有這份資料。
  final AppFontFile? file;

  /// 尚未單獨選過正文時跟隨 App。原本明選的「系統字型」仍跟隨手機。
  static AppFont forReader(String? id) =>
      id == null || id == followApp.id ? followApp : fromStorage(id);

  static final _localId = RegExp(r'^local-[a-f0-9]{64}$');

  static AppFont fromStorage(String? id) {
    if (id != null && _localId.hasMatch(id)) {
      return AppFont._(id, '匯入的字型', null);
    }
    for (final font in values) {
      if (font.id == id) return font;
    }
    return system;
  }
}

/// 一套要下載的字型檔。
final class AppFontFile {
  const AppFontFile({
    required this.family,
    required this.fileName,
    required this.url,
    required this.bytes,
    required this.sha256,
  });

  /// 註冊給排版引擎的字族名稱。
  final String family;
  final String fileName;
  final String url;

  /// 檔案大小（位元組），下載時顯示進度、也先用它粗略核對。
  final int bytes;
  final String sha256;

  /// 給人看的大小，例如「15 MB」。
  String get sizeLabel => '${(bytes / 1000000).round()} MB';
}
