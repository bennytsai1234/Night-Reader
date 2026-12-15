/// 只在選字或試跑時建立。重新分段保留字序，但會增減空白、引號和換行。
/// 每個字各記起點、終點，合段接縫的兩側才能分別落在原換行之前與之後。
final class RuleTextPositions {
  RuleTextPositions(String source, String displayed) {
    var cursor = 0;
    for (var i = 0; i < displayed.length; i++) {
      final unit = displayed[i];
      if (cursor < source.length && unit == source[cursor]) {
        starts.add(cursor);
        ends.add(++cursor);
        continue;
      }
      if (_space.hasMatch(unit)) {
        final start = cursor;
        while (cursor < source.length && _space.hasMatch(source[cursor])) {
          cursor++;
        }
        starts.add(start);
        ends.add(cursor);
        continue;
      }
      while (cursor < source.length) {
        if (_space.hasMatch(source[cursor])) {
          cursor++;
        } else if (unit != source[cursor] &&
            !_quotes.contains(unit) &&
            _quoteLength(source, cursor) > 0) {
          cursor += _quoteLength(source, cursor);
        } else {
          break;
        }
      }
      starts.add(cursor);
      if (_quotes.contains(unit)) {
        // 補出的引號不指向任何原字；單選補出的字時不能誤刪隔壁的字。
        cursor += _quoteLength(source, cursor);
      } else if (cursor < source.length &&
          (unit == source[cursor] ||
              (unit == '。' && source[cursor] == '.') ||
              (unit == '：' && ':,，'.contains(source[cursor])))) {
        cursor++;
      } else {
        throw const FormatException('重新分段後找不到對應的原文');
      }
      ends.add(cursor);
    }
  }

  static final _space = RegExp(r'\s');
  static const _quotes = '"“”「」‘’\'';
  static int _quoteLength(String source, int at) {
    if (at >= source.length) return 0;
    if (_quotes.contains(source[at])) return 1;
    return source.startsWith('&quot;', at) ? 6 : 0;
  }

  final starts = <int>[];
  final ends = <int>[];
}

typedef _Edit = ({int start, int end, int length});

/// 試跑框要顯示規則輸入的完整原行。按實際套用的反序還原位置，避免相同的
/// 句子、刪掉的整行或換出的多個段落讓畫面段號對到別處。
final class RuleInputTrace {
  String input = '';
  final _passes = <List<_Edit>>[];

  void beginRule() => _passes.add([]);

  void record(int start, int end, int length) {
    _passes.last.add((start: start, end: end, length: length));
  }

  int _original(int at, {required bool end}) {
    for (final edits in _passes.reversed) {
      var delta = 0;
      for (final edit in edits) {
        final left = edit.start + delta;
        if (at < left || (end && at == left)) break;
        final right = left + edit.length;
        if (at < right || (end && at == right)) {
          at = end ? edit.end : edit.start;
          delta = 0;
          break;
        }
        delta += edit.length - (edit.end - edit.start);
      }
      at -= delta;
    }
    return at;
  }

  String lines(int start, int end) {
    var from = _original(start, end: false);
    var to = _original(end, end: true);
    while (from > 0 && !'\r\n'.contains(input[from - 1])) {
      from--;
    }
    while (to < input.length && !'\r\n'.contains(input[to])) {
      to++;
    }
    return input.substring(from, to);
  }
}
