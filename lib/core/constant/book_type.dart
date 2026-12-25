class BookType {
  /// 8 文本
  static const int text = 0x08;

  /// 32 有聲（Legado 備份裡的書用這個位元；夜讀的書記的是書源類型）
  static const int audio = 0x20;

  /// 64 圖片
  static const int image = 0x40;

  /// 1024 未正式加入到書架的臨時閱讀書籍
  static const int notShelf = 0x400;

  /// 夜讀匯入的本地書的書源標誌。
  static const String localOrigin = 'local';

  /// Legado 的本地書書源標誌，從 Legado 備份還原的書用它。
  static const String localTag = 'loc_book';

  static bool isOnShelf(int type) => (type & notShelf) == 0;
}
