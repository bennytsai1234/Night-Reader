import 'dart:math';

/// 編出來的小說正文：同一個 [seed] 每次都一樣，不同的 [seed] 是不同的故事。
/// 字取自常用字，照自然的長短分句分段。
String novelText(int seed, {int length = 2500}) {
  final random = Random(seed);
  final text = StringBuffer();
  for (var written = 0; written < length;) {
    text.write('　　');
    for (var i = 2 + random.nextInt(4); i > 0; i--) {
      final words = 6 + random.nextInt(14);
      for (var w = 0; w < words; w++) {
        text.write(_characters[random.nextInt(_characters.length)]);
      }
      text.write(i == 1 ? '。' : '，');
      written += words;
    }
    text.writeln();
  }
  return text.toString();
}

const String _characters =
    '雨夜書鋪燈火長街石橋流水青山白雲故人歸來推門而入舊傘竹簾茶煙窗影風聲月色江湖路遠'
    '刀劍無聲少年抬頭看見天邊一線微光他想起師父說過的話心裡慢慢安靜下來城門外馬車停著'
    '老人坐在樹下喝酒遠處傳鐘聲學徒收拾木匣紙頁泛黃墨香未散誰在樓上唱歌鄰家孩子跑過巷口';
