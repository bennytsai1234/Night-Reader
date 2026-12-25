/// SearchKeyword - 搜尋關鍵字模型
/// (原 Android data/entities/SearchKeyword.kt)
class SearchKeyword {
  String word;
  int usage;
  int lastUseTime;

  SearchKeyword({this.word = '', this.usage = 1, this.lastUseTime = 0});
}
