import 'package:night_reader/core/utils/java_regexp.dart';
import 'package:night_reader/core/utils/lru_map.dart';
import 'package:night_reader/core/engine/parsers/jsoup_text.dart';
import 'package:html/dom.dart';

/// 讀好的選擇器，逐章取值時不必每一章重讀。規則可以把每一章的編號組進選擇
/// 器，存著不丟會一直長，所以照字數算上限（一條另算 64 字）。
final LruMap<String, _Selector> _selectors = LruMap(
  maxSize: 64 * 1024,
  sizeOf: (selector) => selector.source.length + 64,
);

_Selector _selectorFor(String selector) =>
    _selectors.putIfAbsent(selector, () => _Selector(selector));

/// 一次選取：從哪裡開始，與途中數過、查過的東西。選取是同步的，途中不會改
/// 網頁（不跑規則 JS），最外層的選取結束就整份丟掉。
class _Selection {
  _Selection._(
    this.root,
    this.page,
    this._siblings,
    this._copies,
    this._queries,
  );

  static _Selection? _running;
  static _Selection get current => _running!;

  /// 從 [root] 開始跑 [select]；在另一次選取裡面時（`:has`）共用數過的位置。
  static T run<T>(Element root, T Function() select) {
    final outer = _running;
    _running = _Selection._(
      root,
      outer == null ? _pageAround(root) : const [],
      outer?._siblings ?? Map.identity(),
      outer?._copies ?? Map.identity(),
      outer?._queries ?? {},
    );
    try {
      return select();
    } finally {
      _running = outer;
    }
  }

  /// Jsoup 的 root：`:root` 是它，往前找祖先、兄弟也到它為止
  /// （[_matchesWithin]）。`:has` 裡是被檢查的那個元素，和 Jsoup 一樣。
  final Element root;

  /// [root] 外面的 `body` 與 `html`。詳情規則的初始化只找到一個元素時，
  /// Legado 把它重新讀成一份網頁，之後的規則寫 `body .info` 仍選得到；夜讀
  /// 沿用原本的元素，所以往前找到 [root] 之後還看這兩個。
  final List<Element> page;

  static List<Element> _pageAround(Element root) => [
    for (var outer = root.parent; outer != null; outer = outer.parent)
      if (outer.localName == 'body' || outer.localName == 'html') outer,
  ];

  final Map<Node, _Siblings> _siblings;

  /// [parent] 底下的元素與各自的位置，只數一次。逐個元素重數的話，
  /// `dd:gt(8)`、`dt ~ dd` 這類選擇器在幾千章的目錄上是平方級。
  _Siblings siblingsUnder(Node parent) =>
      _siblings[parent] ??= _Siblings(parent);

  /// 套件只能從上層往下查。內容就是一段標籤時，最外層沒有上層，複製一份放進
  /// 臨時的外層。
  Element queryable(Element element) => switch (element.parentNode) {
    Element() || Document() => element,
    _ => _copies[element] ??= _copyUnderParent(element),
  };

  static Element _copyUnderParent(Element element) {
    final copy = element.clone(false);
    Element.tag('div').append(copy);
    return copy;
  }

  final Map<Element, Element> _copies;
  final Map<(Node, String), _QueryResult> _queries;

  /// 套件在 [parent] 底下查 [css] 找不找得到 [element]，同一處只查一次。
  bool finds(Node parent, String css, Element element) =>
      (_queries[(parent, css)] ??= _QueryResult(parent, css)).has(element);
}

class _QueryResult {
  _QueryResult(Node parent, String css) : _found = _query(parent, css);

  static List<Element> _query(Node parent, String css) {
    try {
      return switch (parent) {
        Element() => parent.querySelectorAll(css),
        Document() => parent.querySelectorAll(css),
        _ => const [],
      };
    } catch (_) {
      return const [];
    }
  }

  final List<Element> _found;
  Set<Element>? _set;
  bool _asked = false;

  bool has(Element element) {
    // 只問一次的（逐章核對自己）不必另外做一份索引。
    if (_set == null && !_asked) {
      _asked = true;
      return _found.contains(element);
    }
    return (_set ??= Set.identity()..addAll(_found)).contains(element);
  }
}

/// 同一個父節點底下的元素，照順序。
class _Siblings {
  _Siblings(Node parent)
    : elements = parent.nodes.whereType<Element>().toList(growable: false);

  final List<Element> elements;
  Map<Element, int>? _index;
  bool _asked = false;

  /// 每個元素是同種標籤裡的第幾個，與每種標籤有幾個。
  final List<int> _typeIndex = [];
  final Map<String?, int> _typeCounts = {};

  int indexOf(Element element) {
    // 只問一次的（逐章核對自己）不必另外做一份索引。
    if (_index == null && !_asked) {
      _asked = true;
      return elements.indexOf(element);
    }
    if (_index == null) {
      _index = Map.identity();
      for (final (i, sibling) in elements.indexed) {
        _index![sibling] = i;
      }
    }
    return _index![element]!;
  }

  int typeIndexOf(Element element) {
    _countTypes();
    return _typeIndex[indexOf(element)];
  }

  int typeCount(String? localName) {
    _countTypes();
    return _typeCounts[localName]!;
  }

  void _countTypes() {
    if (_typeIndex.isNotEmpty) return;
    for (final element in elements) {
      final before = _typeCounts[element.localName] ?? 0;
      _typeIndex.add(before);
      _typeCounts[element.localName] = before + 1;
    }
  }
}

/// Jsoup 的 `select`：範圍是 [root] 自己與底下的元素（Legado 的 `@css:`
/// 規則、預設規則與規則 JS 裡的 `select` 都是）。[root] 外面的祖先、兄弟
/// 不算（見 [_matchesWithin]）：從一個章節選 `.list a` 時，`.list` 要是它自己
/// 或在它裡面。
List<Element> selectWithSelfCompat(Element root, String selector) => [
  if (elementMatchesSelectorCompat(root, selector, root: root)) root,
  ..._below(root, selector),
];

/// [root] 底下符合的元素，不含 [root] 自己。
List<Element> _below(Element root, String selector) =>
    _Selection.run(root, () => _selectBelow(root, selector));

/// [element] 本身符不符合 [selector]（逗號分開的任一組）；不需要父節點，
/// 複製出來、還沒放進文件的元素也能比對。給 Jsoup 的 `is()` 與「選取包含
/// 起點自己」用。[root] 是這次選取的起點，沒給就是整棵樹的頂端（Jsoup 的
/// `is()`）。
bool elementMatchesSelectorCompat(
  Element element,
  String selector, {
  Element? root,
}) {
  final parsed = _selectorFor(selector);
  if (parsed.hasUnknownPseudo) return false;
  var top = element;
  while (root == null && top.parent != null) {
    top = top.parent!;
  }
  return _Selection.run(
    root ?? top,
    () => parsed.groups.any((group) => _matchesGroup(element, group)),
  );
}

List<Element> _selectBelow(Element root, String selector) {
  final parsed = _selectorFor(selector);
  if (parsed.hasUnknownPseudo) return [];
  if (parsed.isPlain) {
    return _elementsBelow(root)
        .where(
          (element) => parsed.groups.any(
            (group) =>
                _matchesBaseSelector(element, group.single.compound.base),
          ),
        )
        .toList();
  }
  if (parsed.needsCompat) return _selectOneByOne(root, parsed.groups);
  try {
    final matches = root.querySelectorAll(parsed.css);
    if (!_mayReachOutside(root, parsed.groups)) return matches;
    // 套件往前找祖先、兄弟時不管從哪裡開始查，把靠 [root] 外面才成立的
    // 去掉。
    return matches
        .where(
          (element) =>
              parsed.groups.any((group) => _matchesGroup(element, group)),
        )
        .toList();
  } catch (_) {
    // 套件讀不懂的寫法（`:not(.x, .y)`、數字開頭的類別）自己逐一比對；
    // 寫壞的照舊什麼都不取。
    if (!parsed.isWellFormed) return [];
    return _selectOneByOne(root, parsed.groups);
  }
}

/// [root] 底下的每個元素，照在網頁裡的順序。
List<Element> _elementsBelow(Element root) {
  final found = <Element>[];
  void visit(Element parent) {
    for (final node in parent.nodes) {
      if (node is! Element) continue;
      found.add(node);
      visit(node);
    }
  }

  visit(root);
  return found;
}

/// [groups] 會不會往前找到 [root] 外面：有祖先、兄弟的關係，外面也有
/// 元素。開頭就是關係的（`> a`）一律要核對，它是相對於 [root]。
bool _mayReachOutside(Element root, List<_SelectorGroup> groups) {
  final hasOutside = root.parentNode != null && root.parentNode is! Document;
  return groups.any(
    (group) =>
        group.isNotEmpty &&
        (group.first.combinator != null || (hasOutside && group.length > 1)),
  );
}

List<Element> _selectOneByOne(Element root, List<_SelectorGroup> groups) {
  if (groups.length == 1) return _querySelectorGroupCompat(root, groups.single);
  final matches = {
    for (final group in groups) ..._querySelectorGroupCompat(root, group),
  };
  return _elementsBelow(root).where(matches.contains).toList();
}

bool _needsCompatSelector(String selector) {
  return selector.contains(':contains(') ||
      selector.contains(':containsWholeText(') ||
      selector.contains(':containsWholeOwnText(') ||
      selector.contains(':matchesWholeText(') ||
      selector.contains(':matchesWholeOwnText(') ||
      selector.contains(':containsOwn(') ||
      selector.contains(':containsData(') ||
      selector.contains(':matches(') ||
      selector.contains(':matchesOwn(') ||
      selector.contains(':lt(') ||
      selector.contains(':gt(') ||
      selector.contains(':only-child') ||
      selector.contains(':only-of-type') ||
      selector.contains(':empty') ||
      selector.contains(':root') ||
      selector.contains(':has(') ||
      _hasRegexAttributeSelector(selector) ||
      _hasExactAttributeSelector(selector) ||
      selector.contains(':eq(') ||
      selector.contains(':nth-child(') ||
      selector.contains(':nth-last-child(') ||
      selector.contains(':nth-of-type(') ||
      selector.contains(':nth-last-of-type(') ||
      selector.contains(':first-child') ||
      selector.contains(':last-child') ||
      selector.contains(':first-of-type') ||
      selector.contains(':last-of-type');
}

List<Element> _querySelectorGroupCompat(Element root, _SelectorGroup group) {
  if (group.isEmpty) return [];
  final base = group.last.compound.base;
  List<Element> candidates;
  try {
    // 屬性相等照 Jsoup 不分大小寫，瀏覽器的選擇器分大小寫，選出的候選
    // 會少：有屬性相等時自己逐一比對。
    candidates = base.matchesAll || base.isDirect || base.hasExactAttribute
        ? _elementsBelow(root)
        : root.querySelectorAll(base.css);
  } catch (_) {
    candidates = _elementsBelow(root);
  }
  return candidates.where((element) => _matchesGroup(element, group)).toList();
}

/// [group] 的每一段都要符合，往前找的元素不超出這次選取的起點。
bool _matchesGroup(Element element, _SelectorGroup group) =>
    group.isNotEmpty &&
    _matchesWithin(element, group, group.length - 1, _Selection.current.root);

/// [element] 符合 [segments] 到第 [index] 段。往前找的祖先、兄弟到 [root]
/// 為止（可以是 [root] 自己），同 Jsoup 1.16.2 的 `StructuralEvaluator`，
/// 外面只多看 `body` 與 `html`（[_Selection.page]）；
/// `>` 例外，它的 `ImmediateParentRun` 只看父元素、不看 [root]，從章節選
/// `ul > li` 選得到章節自己。
bool _matchesWithin(
  Element element,
  _SelectorGroup segments,
  int index,
  Element root,
) {
  if (!_matchesCompoundSelector(element, segments[index].compound)) {
    return false;
  }
  final combinator = segments[index].combinator;
  if (index == 0) {
    // 開頭就是關係的（`> a`）相對於 [root]；兄弟都在外面，沒有符合的。
    return switch (combinator) {
      null || ' ' => true,
      '>' => identical(element.parent, root),
      _ => false,
    };
  }
  var atRoot = identical(element, root);
  if (combinator == '>' || !atRoot) {
    for (final previous in _relatedElementsForCombinator(
      element,
      combinator ?? ' ',
    )) {
      if (_matchesWithin(previous, segments, index - 1, root)) return true;
      atRoot = identical(previous, root);
      if (atRoot) break;
    }
  }
  return atRoot &&
      (combinator ?? ' ') == ' ' &&
      _Selection.current.page.any(
        (outer) => _matchesWithin(outer, segments, index - 1, root),
      );
}

Iterable<Element> _relatedElementsForCombinator(
  Element element,
  String combinator,
) sync* {
  switch (combinator) {
    case '>':
      final parent = element.parent;
      if (parent != null) yield parent;
      return;
    case '+' || '~':
      final siblings = _siblingsOf(element);
      if (siblings == null) return;
      for (var i = siblings.indexOf(element) - 1; i >= 0; i--) {
        yield siblings.elements[i];
        if (combinator == '+') return;
      }
      return;
    case ' ':
    default:
      var parent = element.parent;
      while (parent != null) {
        yield parent;
        parent = parent.parent;
      }
      return;
  }
}

/// [element] 和它的兄弟；沒有父節點時是 null。
_Siblings? _siblingsOf(Element element) {
  final parent = element.parentNode;
  return parent == null ? null : _Selection.current.siblingsUnder(parent);
}

bool _matchesCompoundSelector(Element element, _ParsedCompoundSelector parsed) {
  if (!_matchesBaseSelector(element, parsed.base)) {
    return false;
  }
  for (final attributeRegex in parsed.attributeRegexes) {
    // Jsoup `AttributeWithValueMatching`：沒有這個屬性就不算。
    final value = element.attributes[attributeRegex.name];
    if (value == null || !attributeRegex.pattern.hasMatch(value)) {
      return false;
    }
  }

  // Jsoup：:contains 不分大小寫、比對空白整理過的文字；:matches 用正規式
  // 在同樣的文字裡找。
  if (parsed.containsValues.isNotEmpty || parsed.matchesPatterns.isNotEmpty) {
    final text = jsoupText(element);
    final lower = text.toLowerCase();
    if (!parsed.containsValues.every(lower.contains)) {
      return false;
    }
    if (!parsed.matchesPatterns.every((pattern) => pattern.hasMatch(text))) {
      return false;
    }
  }
  if (parsed.containsOwnValues.isNotEmpty ||
      parsed.matchesOwnPatterns.isNotEmpty) {
    final ownText = jsoupOwnText(element);
    final lower = ownText.toLowerCase();
    if (!parsed.containsOwnValues.every(lower.contains)) {
      return false;
    }
    if (!parsed.matchesOwnPatterns.every(
      (pattern) => pattern.hasMatch(ownText),
    )) {
      return false;
    }
  }
  if (parsed.wholeText.isNotEmpty &&
      !parsed.wholeText.matches(jsoupWholeText(element))) {
    return false;
  }
  if (parsed.wholeOwnText.isNotEmpty &&
      !parsed.wholeOwnText.matches(jsoupWholeText(element, ownOnly: true))) {
    return false;
  }
  if (parsed.containsDataValues.isNotEmpty) {
    final data = _elementData(element).toLowerCase();
    if (!parsed.containsDataValues.every(data.contains)) {
      return false;
    }
  }
  // 逗號分開的幾組，有一組成立就算。
  for (final groups in parsed.hasGroups) {
    if (!groups.any((group) => _hasGroup(element, group))) return false;
  }
  for (final groups in parsed.notGroups) {
    if (groups.any((group) => _matchesGroup(element, group))) return false;
  }
  for (final pseudo in parsed.structuralPseudos) {
    if (!_matchesStructuralPseudo(element, pseudo)) {
      return false;
    }
  }
  return true;
}

bool _matchesBaseSelector(Element element, _BaseSelector base) {
  if (base.matchesAll) return true;
  if (base.isDirect) {
    if (base.tag != null && element.localName != base.tag) return false;
    if (base.id != null && element.id != base.id) return false;
    if (base.classes.isNotEmpty) {
      final own = element.classes;
      if (!base.classes.every(own.contains)) return false;
    }
    return base.attributes.every((attribute) => attribute.matches(element)) &&
        _matchesExactAttributes(element, base.exactAttributes);
  }
  if (base.rest case final rest?) {
    // 剩下的條件另外比，屬性相等仍照 Jsoup 忽略大小寫。
    return _matchesExactAttributes(element, base.exactAttributes) &&
        _matchesBaseSelector(element, rest);
  }
  // 已經在逐一比對候選。只用套件查剩下的條件，不能把同一條規則
  // 再交回相容查詢，否則它會從父節點找到自己，一直繞回這裡。
  final target = _Selection.current.queryable(element);
  return _Selection.current.finds(target.parentNode!, base.css, target);
}

/// Jsoup `AttributeWithValue`：有這個屬性，值去掉頭尾空白後不分大小寫相等。
bool _matchesExactAttributes(
  Element element,
  List<_AttributeExactSelector> attributes,
) {
  for (final attribute in attributes) {
    final value = element.attributes[attribute.name];
    if (value == null || value.trim().toLowerCase() != attribute.value) {
      return false;
    }
  }
  return true;
}

List<String> _splitSelectorList(String selector) {
  return _splitSelectorAtTopLevel(selector, ',');
}

/// 逗號後面那幾組開頭的關係不算（`a, > b` 等於 `a, b`），同 Jsoup 的
/// `QueryParser.consumeSubQuery`；只有整條開頭的才相對於起點。
List<_SelectorGroup> _readGroups(String selector) => [
  for (final (i, group) in _splitSelectorList(selector).indexed)
    if (group.trim().isNotEmpty)
      _parseSelectorSegments(group.trim(), afterComma: i > 0),
];

_SelectorGroup _parseSelectorSegments(
  String selector, {
  required bool afterComma,
}) {
  final segments = <_SelectorSegment>[];
  final current = StringBuffer();
  final nesting = _SelectorNesting();
  String? combinator;

  void flushCurrent() {
    final compound = current.toString().trim();
    if (compound.isEmpty) return;
    segments.add(_SelectorSegment(compound, combinator));
    current.clear();
    combinator = null;
  }

  for (var i = 0; i < selector.length; i++) {
    final char = selector[i];
    if (nesting.takes(selector, i)) {
      current.write(char);
      continue;
    }
    if (nesting.isTopLevel) {
      if (char == '>' || char == '+' || char == '~') {
        flushCurrent();
        if (afterComma && segments.isEmpty) continue;
        combinator ??= char;
        continue;
      }
      if (_isWhitespace(char)) {
        final nextNonWhitespace = _findNextNonWhitespace(selector, i + 1);
        if (current.isNotEmpty &&
            nextNonWhitespace != null &&
            !'>+~'.contains(nextNonWhitespace)) {
          flushCurrent();
          combinator = ' ';
        }
        continue;
      }
    }
    current.write(char);
  }

  flushCurrent();
  return segments;
}

_ParsedCompoundSelector _parseCompoundSelector(String compound) {
  final base = StringBuffer();
  final containsValues = <String>[];
  final containsOwnValues = <String>[];
  final containsDataValues = <String>[];
  final wholeText = <Pattern>[];
  final wholeOwnText = <Pattern>[];
  final matchesPatterns = <RegExp>[];
  final matchesOwnPatterns = <RegExp>[];
  final hasGroups = <List<_SelectorGroup>>[];
  final notGroups = <List<_SelectorGroup>>[];
  final structuralPseudos = <_StructuralPseudo>[];
  final selectorArguments = <String>[];

  final nesting = _SelectorNesting();
  for (var i = 0; i < compound.length; i++) {
    if (nesting.takes(compound, i) ||
        !nesting.isTopLevel ||
        compound[i] != ':') {
      base.write(compound[i]);
      continue;
    }
    final pseudo =
        _matchPseudo(compound, i, ':containsWholeText(') ??
        _matchPseudo(compound, i, ':containsWholeOwnText(') ??
        _matchPseudo(compound, i, ':matchesWholeText(') ??
        _matchPseudo(compound, i, ':matchesWholeOwnText(') ??
        _matchPseudo(compound, i, ':containsOwn(') ??
        _matchPseudo(compound, i, ':containsData(') ??
        _matchPseudo(compound, i, ':contains(') ??
        _matchPseudo(compound, i, ':matchesOwn(') ??
        _matchPseudo(compound, i, ':matches(') ??
        _matchPseudo(compound, i, ':has(') ??
        _matchPseudo(compound, i, ':not(') ??
        _matchPseudo(compound, i, ':eq(') ??
        _matchPseudo(compound, i, ':lt(') ??
        _matchPseudo(compound, i, ':gt(') ??
        _matchPseudo(compound, i, ':nth-last-of-type(') ??
        _matchPseudo(compound, i, ':nth-of-type(') ??
        _matchPseudo(compound, i, ':nth-last-child(') ??
        _matchPseudo(compound, i, ':nth-child(');
    if (pseudo == null) {
      final simplePseudo =
          _matchSimplePseudo(compound, i, ':first-child') ??
          _matchSimplePseudo(compound, i, ':last-child') ??
          _matchSimplePseudo(compound, i, ':first-of-type') ??
          _matchSimplePseudo(compound, i, ':last-of-type') ??
          _matchSimplePseudo(compound, i, ':only-child') ??
          _matchSimplePseudo(compound, i, ':only-of-type') ??
          _matchSimplePseudo(compound, i, ':empty') ??
          _matchSimplePseudo(compound, i, ':root');
      if (simplePseudo != null) {
        structuralPseudos.add(_StructuralPseudo(simplePseudo.name));
        i = simplePseudo.endIndex;
        continue;
      }
      base.write(compound[i]);
      continue;
    }

    if (pseudo.name.contains('Whole')) {
      // Jsoup 的 whole 系列保留大小寫、空白和換行；字面值才拿掉跳脫。
      if (pseudo.argument.isEmpty) {
        base.write(compound.substring(i, pseudo.endIndex + 1));
      } else {
        final target = pseudo.name.endsWith('OwnText')
            ? wholeOwnText
            : wholeText;
        target.add(
          pseudo.name.startsWith(':matches')
              ? javaRegExp(pseudo.argument)
              : _literalArgument(pseudo.argument),
        );
      }
    } else if (pseudo.name == ':contains') {
      final value = _literalArgument(_normalizeContainsNeedle(pseudo.argument));
      if (value.isNotEmpty) containsValues.add(value.toLowerCase());
    } else if (pseudo.name == ':containsOwn') {
      final value = _literalArgument(_normalizeContainsNeedle(pseudo.argument));
      if (value.isNotEmpty) containsOwnValues.add(value.toLowerCase());
    } else if (pseudo.name == ':containsData') {
      final value = _literalArgument(_normalizeContainsNeedle(pseudo.argument));
      if (value.isNotEmpty) containsDataValues.add(value.toLowerCase());
    } else if (pseudo.name == ':matches') {
      matchesPatterns.add(
        javaRegExp(_normalizeContainsNeedle(pseudo.argument)),
      );
    } else if (pseudo.name == ':matchesOwn') {
      matchesOwnPatterns.add(
        javaRegExp(_normalizeContainsNeedle(pseudo.argument)),
      );
    } else if (pseudo.name == ':has') {
      selectorArguments.add(pseudo.argument);
      if (pseudo.argument.trim().isNotEmpty) {
        hasGroups.add(_readGroups(pseudo.argument));
      }
    } else if (pseudo.name == ':not') {
      selectorArguments.add(pseudo.argument);
      if (pseudo.argument.trim().isNotEmpty) {
        notGroups.add(_readGroups(pseudo.argument));
      }
    } else {
      structuralPseudos.add(
        _StructuralPseudo(pseudo.name, pseudo.argument.trim()),
      );
    }
    i = pseudo.endIndex;
  }

  final extracted = _extractRegexAttributeSelectors(base.toString().trim());

  return _ParsedCompoundSelector(
    base: _BaseSelector(extracted.baseSelector),
    attributeRegexes: extracted.attributeRegexes,
    containsValues: containsValues,
    containsOwnValues: containsOwnValues,
    containsDataValues: containsDataValues,
    wholeText: wholeText,
    wholeOwnText: wholeOwnText,
    matchesPatterns: matchesPatterns,
    matchesOwnPatterns: matchesOwnPatterns,
    hasGroups: hasGroups,
    notGroups: notGroups,
    structuralPseudos: structuralPseudos,
    selectorArguments: selectorArguments,
  );
}

_SimplePseudoMatch? _matchSimplePseudo(String input, int index, String name) {
  if (!input.startsWith(name, index)) return null;
  return _SimplePseudoMatch(name: name, endIndex: index + name.length - 1);
}

_PseudoMatch? _matchPseudo(String input, int index, String prefix) {
  if (!input.startsWith(prefix, index)) return null;
  final openParenIndex = index + prefix.length - 1;
  final closeParenIndex = _findMatchingParen(input, openParenIndex);
  if (closeParenIndex == -1) return null;
  return _PseudoMatch(
    name: prefix.substring(0, prefix.length - 1),
    argument: input.substring(openParenIndex + 1, closeParenIndex),
    endIndex: closeParenIndex,
  );
}

int _findMatchingParen(String input, int openParenIndex) {
  final nesting = _SelectorNesting();
  for (var i = openParenIndex; i < input.length; i++) {
    nesting.takes(input, i);
    if (!nesting.inParens) return i;
  }
  return -1;
}

List<String> _splitSelectorAtTopLevel(String input, String delimiter) {
  final parts = <String>[];
  final current = StringBuffer();
  final nesting = _SelectorNesting();

  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (nesting.takes(input, i)) {
      current.write(char);
      continue;
    }
    if (nesting.isTopLevel && input.startsWith(delimiter, i)) {
      parts.add(current.toString());
      current.clear();
      i += delimiter.length - 1;
      continue;
    }
    current.write(char);
  }

  parts.add(current.toString());
  return parts;
}

/// 掃一段選擇器時目前在不在引號、方括號或小括號裡。
class _SelectorNesting {
  int _parens = 0;
  int _brackets = 0;
  String? _quote;
  bool _escaped = false;

  bool get inParens => _parens != 0;
  bool get isTopLevel => !inParens && _brackets == 0;

  /// 第 [i] 個字是引號裡的字、引號或括號：記下來，這個字照原樣留著。
  bool takes(String input, int i) {
    final char = input[i];
    // 跳脫的括號只代表文字。分組、分段及找條件結尾都照這個層級。
    if (_escaped) {
      _escaped = false;
      return true;
    }
    if (char == r'\') {
      _escaped = true;
      return true;
    }
    if (_quote != null) {
      if (char == _quote) _quote = null;
      return true;
    }
    switch (char) {
      case '"' || "'":
        _quote = char;
      case '[':
        _brackets++;
      case ']':
        if (_brackets > 0) _brackets--;
      case '(':
        _parens++;
      case ')':
        if (_parens > 0) _parens--;
      default:
        return false;
    }
    return true;
  }
}

String? _findNextNonWhitespace(String input, int start) {
  for (var i = start; i < input.length; i++) {
    if (!_isWhitespace(input[i])) return input[i];
  }
  return null;
}

bool _isWhitespace(String char) => char.trim().isEmpty;

String _literalArgument(String value) => value.replaceAllMapped(
  RegExp(r'\\(.)', dotAll: true),
  (match) => match[1]!,
);

/// Jsoup 的屬性值可以不加引號（`a[href^=/book/]`），CSS 不行：`=`、`^=`、
/// `$=`、`*=`、`|=` 後面沒有引號的值補上引號。`~=` 在 Jsoup 是正規式，
/// 另外處理。
String normalizeCssSelectorCompat(String selector) {
  return selector.replaceAllMapped(
    RegExp(r'\[([^\s~\^\$\*\|=\]]+)\s*([\^\$\*\|]?=)\s*([^\]]+)\]'),
    (match) {
      final attr = match.group(1)!.trim();
      final operator = match.group(2)!;
      final value = match.group(3)!.trim();
      if (value.startsWith('"') || value.startsWith("'")) {
        return match.group(0)!;
      }
      return '[$attr$operator"$value"]';
    },
  );
}

bool _hasExactAttributeSelector(String selector) {
  return RegExp(r'\[\s*([^\s~\^\$\*\|=\]]+)\s*=\s*([^\]]+)\]')
      .hasMatch(selector);
}

bool _hasRegexAttributeSelector(String selector) {
  return _extractRegexAttributeSelectors(selector).attributeRegexes.isNotEmpty;
}

({String baseSelector, List<_AttributeRegexSelector> attributeRegexes})
_extractRegexAttributeSelectors(String selector) {
  final attributeRegexes = <_AttributeRegexSelector>[];
  // Jsoup `QueryParser.byAttribute`：`[屬性~=正則]` 的值不管長什麼樣都是正則
  // （加了引號的，引號也是正則的一部分），方括號照配對找結尾（正則裡的
  // `[0-9]` 不算結尾）。
  final normalized = _replaceAttributeBrackets(selector, (inner) {
    final match = RegExp(r'^\s*([^\s~=\]]+)\s*~=\s*([\s\S]+)$')
        .firstMatch(inner);
    if (match == null) return null;
    final name = match.group(1)!.trim().toLowerCase();
    final rawPattern = match.group(2)!.trim();
    if (rawPattern.isEmpty) return null;
    final pattern = _buildRegexAttributePattern(rawPattern);
    if (pattern == null) return null;
    attributeRegexes.add(_AttributeRegexSelector(name: name, pattern: pattern));
    return '';
  });
  return (baseSelector: normalized.trim(), attributeRegexes: attributeRegexes);
}

({String baseSelector, List<_AttributeExactSelector> attributeSelectors})
_extractExactAttributeSelectors(String selector) {
  final attributeSelectors = <_AttributeExactSelector>[];
  final normalized = _replaceAttributeBrackets(selector, (inner) {
    final match = RegExp(r'^\s*([^\s~\^\$\*\|=\]]+)\s*=\s*([\s\S]+)$')
        .firstMatch(inner);
    if (match == null) return null;
    final name = match.group(1)!.trim().toLowerCase();
    final rawValue = match.group(2)!.trim();
    if (rawValue.isEmpty || _looksLikeRegexAttributeValue(rawValue)) {
      return null;
    }
    final value = _unwrapCssAttributeValue(rawValue);
    attributeSelectors.add(
      _AttributeExactSelector(name: name, value: value.trim().toLowerCase()),
    );
    return '';
  });
  return (
    baseSelector: normalized.trim(),
    attributeSelectors: attributeSelectors,
  );
}

/// 選擇器裡每一段最外層的 `[…]`（方括號照配對、引號裡的不算，同 Jsoup
/// `TokenQueue.chompBalanced`）交給 [replace]；它回 null 時照原樣留著。
String _replaceAttributeBrackets(
  String selector,
  String? Function(String inner) replace,
) {
  if (!selector.contains('[')) return selector;
  final out = StringBuffer();
  var i = 0;
  while (i < selector.length) {
    if (selector[i] != '[') {
      out.write(selector[i]);
      i++;
      continue;
    }
    var depth = 0;
    String? quote;
    var end = -1;
    for (var j = i; j < selector.length; j++) {
      final c = selector[j];
      if (c == r'\') {
        j++;
      } else if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '[') {
        depth++;
      } else if (c == ']') {
        depth--;
        if (depth == 0) {
          end = j;
          break;
        }
      }
    }
    if (end < 0) {
      out.write(selector.substring(i));
      break;
    }
    out.write(
      replace(selector.substring(i + 1, end)) ?? selector.substring(i, end + 1),
    );
    i = end + 1;
  }
  return out.toString();
}

bool _looksLikeRegexAttributeValue(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
      (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
    return false;
  }
  return trimmed.startsWith('/') ||
      trimmed.contains(r'\') ||
      trimmed.contains('+') ||
      trimmed.contains('*') ||
      trimmed.contains('?') ||
      trimmed.contains('(') ||
      trimmed.contains('[') ||
      trimmed.contains('{') ||
      trimmed.contains('|') ||
      trimmed.contains('^') ||
      trimmed.contains(r'$');
}

RegExp? _buildRegexAttributePattern(String rawPattern) {
  try {
    return javaRegExp(rawPattern.trim());
  } catch (_) {
    return null;
  }
}

String _normalizeContainsNeedle(String value) {
  final trimmed = value.trim();
  if (trimmed.length >= 2 &&
      ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
          (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

String _unwrapCssAttributeValue(String value) {
  final trimmed = value.trim();
  if (trimmed.length >= 2 &&
      ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
          (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

/// 一條讀好的選擇器。各段用到才讀：裡面有不合法的正則時，讀到那裡才丟錯。
class _Selector {
  _Selector(this.source);

  final String source;

  /// 交給套件查的寫法。
  late final String css = normalizeCssSelectorCompat(source);

  /// 逗號分開的幾組。
  late final List<_SelectorGroup> groups = _readGroups(css);

  /// 這版 Jsoup 只接受能解析的條件。瀏覽器支援的 :link 等條件會另有
  /// 意義，不能交給它猜。逗號分組和 :not 裡有一處無效，整條都不取。
  late final bool hasUnknownPseudo =
      css.contains(':') && groups.any(_hasUnknownPseudo);

  late final bool needsCompat = _needsCompatSelector(css);

  /// 每一組、每一段（含 `:not`、`:has` 裡的）都讀得懂。
  late final bool isWellFormed = _isWellFormed(css, groups);

  /// 每一組都只有一段，而且只看標籤、ID、類別與屬性。
  late final bool isPlain =
      isWellFormed &&
      groups.every(
        (group) =>
            group.length == 1 &&
            group.single.combinator == null &&
            group.single.compound.isPlain,
      );
}

bool _isWellFormed(String css, List<_SelectorGroup> groups) =>
    _splitSelectorList(css).every(
      (group) => group.trim().isNotEmpty && !_hasDanglingCombinator(group),
    ) &&
    groups.every(
      (group) => group.every(
        (segment) =>
            segment.compound.base.isReadable &&
            segment.compound.selectorArguments.every(
              (argument) => _isWellFormed(argument, _readGroups(argument)),
            ),
      ),
    );

/// 有沒有落單的關係符號（`a >`、`a > + b`）；開頭的 `> a` 是合法的。
bool _hasDanglingCombinator(String group) {
  final nesting = _SelectorNesting();
  var waiting = false;
  for (var i = 0; i < group.length; i++) {
    final isCombinator =
        !nesting.takes(group, i) &&
        nesting.isTopLevel &&
        '>+~'.contains(group[i]);
    if (isCombinator && waiting) return true;
    if (isCombinator || !_isWhitespace(group[i])) waiting = isCombinator;
  }
  return waiting;
}

/// 一組選擇器：`ul > li a` 是三段。
typedef _SelectorGroup = List<_SelectorSegment>;

class _SelectorSegment {
  _SelectorSegment(this._text, this.combinator);

  final String _text;

  /// 和前一段的關係；第一段開頭就有時（`> a`）是和起點的關係。
  final String? combinator;
  late final _ParsedCompoundSelector compound = _parseCompoundSelector(_text);
}

bool _hasUnknownPseudo(_SelectorGroup group) => group.any((segment) {
  final compound = segment.compound;
  final base = compound.base.css;
  final nesting = _SelectorNesting();
  for (var i = 0; i < base.length; i++) {
    if (nesting.takes(base, i) || !nesting.isTopLevel) continue;
    if (base[i] == ':') return true;
  }
  return [
    ...compound.hasGroups,
    ...compound.notGroups,
  ].any((groups) => groups.any(_hasUnknownPseudo));
});

/// 只看一個元素自己的條件：標籤、ID、類別與屬性。
class _BaseSelector {
  _BaseSelector(String selector)
    : css = normalizeCssSelectorCompat(selector.trim()) {
    final extracted = _extractExactAttributeSelectors(css);
    exactAttributes = extracted.attributeSelectors;
    final others = <_AttributeSelector>[];
    final name = _replaceAttributeBrackets(extracted.baseSelector, (inner) {
      final match = _AttributeSelector.shape.firstMatch(inner);
      if (match == null) return null;
      others.add(
        _AttributeSelector(
          match[1]!.toLowerCase(),
          match[2] ?? '',
          match[3] ?? '',
        ),
      );
      return '';
    });
    attributes = others;
    // 屬性寫在標籤、類別後面的才拆，`a[href]b` 不能當成 `ab`。
    final match = extracted.baseSelector.startsWith(name)
        ? _shape.firstMatch(name)
        : null;
    isDirect = match != null;
    tag = match?.group(1)?.toLowerCase();
    id = match?.group(2)?.substring(1);
    classes = [
      for (final name in (match?.group(3) ?? '').split('.'))
        if (name.isNotEmpty) name,
    ];
    rest = isDirect || exactAttributes.isEmpty || !_isOneElement(css)
        ? null
        : _BaseSelector(extracted.baseSelector);
  }

  static final RegExp _shape = RegExp(
    r'^([a-zA-Z\u00A0-\uFFFF][\w\u00A0-\uFFFF-]*)?(#[\w\u00A0-\uFFFF-]+)?'
    r'((?:\.[\w\u00A0-\uFFFF-]+)*)$',
  );

  /// 只拆同一個元素的條件。屬性值裡的 https:、空格、加號或逗號
  /// 都是值的一部分，不能讓前面的等值條件退回區分大小寫的查詢。
  static bool _isOneElement(String selector) {
    final nesting = _SelectorNesting();
    for (var i = 0; i < selector.length; i++) {
      if (nesting.takes(selector, i) || !nesting.isTopLevel) continue;
      if (':>+~,'.contains(selector[i]) || _isWhitespace(selector[i])) {
        return false;
      }
    }
    return true;
  }

  final String css;
  bool get matchesAll => css.isEmpty || css == '*';
  late final bool hasExactAttribute = _hasExactAttributeSelector(css);

  late final bool isReadable =
      matchesAll || isDirect || (rest?.isReadable ?? _libraryReads(css));

  static bool _libraryReads(String css) {
    try {
      Element.tag('a').querySelector(css);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 屬性相等的條件；其餘的在 [tag]、[id]、[classes]、[attributes]，或拆不開
  /// 時在 [rest]。
  late final List<_AttributeExactSelector> exactAttributes;
  late final List<_AttributeSelector> attributes;

  /// 這幾樣直接比得完。
  late final bool isDirect;
  late final String? tag;
  late final String? id;
  late final List<String> classes;

  /// 拿掉屬性相等之後剩下的條件；沒有拿掉東西時是 null，整條交給套件。
  late final _BaseSelector? rest;
}

extension on List<Pattern> {
  bool matches(String text) => every((pattern) => text.contains(pattern));
}

class _ParsedCompoundSelector {
  final _BaseSelector base;

  /// 只有 [base] 的條件，而且直接比得完。
  bool get isPlain =>
      (base.matchesAll || base.isDirect) &&
      attributeRegexes.isEmpty &&
      containsValues.isEmpty &&
      containsOwnValues.isEmpty &&
      containsDataValues.isEmpty &&
      wholeText.isEmpty &&
      wholeOwnText.isEmpty &&
      matchesPatterns.isEmpty &&
      matchesOwnPatterns.isEmpty &&
      hasGroups.isEmpty &&
      notGroups.isEmpty &&
      structuralPseudos.isEmpty;
  final List<_AttributeRegexSelector> attributeRegexes;
  final List<String> containsValues;
  final List<String> containsOwnValues;
  final List<String> containsDataValues;
  final List<Pattern> wholeText;
  final List<Pattern> wholeOwnText;
  final List<RegExp> matchesPatterns;
  final List<RegExp> matchesOwnPatterns;
  final List<List<_SelectorGroup>> hasGroups;
  final List<List<_SelectorGroup>> notGroups;
  final List<_StructuralPseudo> structuralPseudos;

  /// `:has`、`:not` 括號裡的原文。
  final List<String> selectorArguments;

  const _ParsedCompoundSelector({
    required this.base,
    required this.attributeRegexes,
    required this.containsValues,
    required this.containsOwnValues,
    required this.containsDataValues,
    required this.wholeText,
    required this.wholeOwnText,
    required this.matchesPatterns,
    required this.matchesOwnPatterns,
    required this.hasGroups,
    required this.notGroups,
    required this.structuralPseudos,
    required this.selectorArguments,
  });
}

class _AttributeRegexSelector {
  final String name;
  final RegExp pattern;

  const _AttributeRegexSelector({required this.name, required this.pattern});
}

class _AttributeExactSelector {
  final String name;
  final String value;

  const _AttributeExactSelector({required this.name, required this.value});
}

/// `[href]`、`[href^="/book/"]`、`$=`、`*=`：照字面比，大小寫要一樣。
class _AttributeSelector {
  const _AttributeSelector(this.name, this.operator, this.value);

  /// 值裡有跳脫、引號或 CSS 註解記號的不在這裡，交給套件讀。
  static final RegExp shape = RegExp(
    r'''^([A-Za-z_][\w-]*)(?:([\^$*])="([^"'\\*<>\x00-\x1F]*)")?$''',
  );

  final String name;
  final String operator;
  final String value;

  bool matches(Element element) {
    final actual = element.attributes[name];
    if (actual == null) return false;
    return switch (operator) {
      '^' => actual.startsWith(value),
      r'$' => actual.endsWith(value),
      '*' => actual.contains(value),
      _ => true,
    };
  }
}

class _PseudoMatch {
  final String name;
  final String argument;
  final int endIndex;

  const _PseudoMatch({
    required this.name,
    required this.argument,
    required this.endIndex,
  });
}

class _SimplePseudoMatch {
  final String name;
  final int endIndex;

  const _SimplePseudoMatch({required this.name, required this.endIndex});
}

class _StructuralPseudo {
  final String name;
  final String? argument;

  _StructuralPseudo(this.name, [this.argument]);

  /// `:eq(n)` 這類的數字；不是數字時是 null。
  late final int? index = int.tryParse(argument ?? '');

  /// `an+b`；讀不懂時是 null。
  late final ({int a, int b})? nth = _parseNthExpression(argument);
}

bool _matchesStructuralPseudo(Element element, _StructuralPseudo pseudo) {
  switch (pseudo.name) {
    case ':first-child':
      return _elementIndex(element) == 0;
    case ':last-child':
      return _elementIndexFromEnd(element) == 0;
    case ':first-of-type':
      return _typeIndex(element) == 0;
    case ':last-of-type':
      return _typeIndexFromEnd(element) == 0;
    case ':eq':
      final index = pseudo.index;
      return index != null && _elementIndex(element) == index;
    case ':lt':
      final index = pseudo.index;
      return index != null && _elementIndex(element) < index;
    case ':gt':
      final index = pseudo.index;
      return index != null && _elementIndex(element) > index;
    case ':only-child':
      return (_countedSiblings(element)?.elements.length ?? 1) == 1;
    case ':only-of-type':
      return (_countedSiblings(element)?.typeCount(element.localName) ?? 1) ==
          1;
    case ':root':
      // Jsoup：這次選取的起點（從文件選是 <html>）。
      return identical(element, _Selection.current.root);
    case ':empty':
      // Jsoup 1.16.2 IsEmpty：照順序看，註解跳過；碰到的第一個文字節點是
      // 空白就算空（後面還有元素也一樣），碰到元素就不是。
      for (final node in element.nodes) {
        if (node is Text) return _jsoupBlank.hasMatch(node.data);
        if (node is! Comment) return false;
      }
      return true;
    case ':nth-child':
      return _matchesNth(_elementIndex(element) + 1, pseudo.nth);
    case ':nth-last-child':
      return _matchesNth(_elementIndexFromEnd(element) + 1, pseudo.nth);
    case ':nth-of-type':
      return _matchesNth(_typeIndex(element) + 1, pseudo.nth);
    case ':nth-last-of-type':
      return _matchesNth(_typeIndexFromEnd(element) + 1, pseudo.nth);
    default:
      return true;
  }
}

/// 算位置用的兄弟；父節點不是元素時（`<html>`、拿下來的元素）是 null，
/// 位置都算第一個。
_Siblings? _countedSiblings(Element element) =>
    element.parent == null ? null : _siblingsOf(element);

int _elementIndex(Element element) =>
    _countedSiblings(element)?.indexOf(element) ?? 0;

int _elementIndexFromEnd(Element element) {
  final siblings = _countedSiblings(element);
  if (siblings == null) return 0;
  return siblings.elements.length - siblings.indexOf(element) - 1;
}

int _typeIndex(Element element) =>
    _countedSiblings(element)?.typeIndexOf(element) ?? 0;

int _typeIndexFromEnd(Element element) {
  final siblings = _countedSiblings(element);
  if (siblings == null) return 0;
  return siblings.typeCount(element.localName) -
      siblings.typeIndexOf(element) -
      1;
}

({int a, int b})? _parseNthExpression(String? expression) {
  if (expression == null) return null;
  final normalized = expression.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  if (normalized.isEmpty) return null;
  if (normalized == 'odd') return (a: 2, b: 1);
  if (normalized == 'even') return (a: 2, b: 0);

  final direct = int.tryParse(normalized);
  if (direct != null) return (a: 0, b: direct);

  final match = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(normalized);
  if (match == null) return null;

  final aToken = match.group(1) ?? '';
  final bToken = match.group(2);
  final a = aToken.isEmpty || aToken == '+'
      ? 1
      : aToken == '-'
      ? -1
      : int.tryParse(aToken);
  final b = bToken == null ? 0 : int.tryParse(bToken);
  return a == null || b == null ? null : (a: a, b: b);
}

bool _matchesNth(int index1Based, ({int a, int b})? nth) {
  if (nth == null) return false;
  final (:a, :b) = nth;
  if (a == 0) return index1Based == b;

  final delta = index1Based - b;
  if (delta.remainder(a) != 0) return false;
  return delta ~/ a >= 0;
}

class SourceRule {
  bool isCss = false;
  late String elementsRule;

  SourceRule(String ruleStr) {
    if (ruleStr.toUpperCase().startsWith('@CSS:')) {
      isCss = true;
      elementsRule = ruleStr.substring(5).trim();
    } else {
      elementsRule = ruleStr;
    }
  }
}

/// 空格分開的每個類別都要有。
String _classSelector(String classNames) => classNames
    .split(' ')
    .where((name) => name.isNotEmpty)
    .map((name) => '.$name')
    .join();

class ElementsSingle {
  String split = '.';
  String beforeRule = '';
  final List<int> indexDefault = [];
  final List<dynamic> indexes = [];

  List<Element> getElementsSingle(Element temp, String rule) {
    split = '.';
    beforeRule = '';
    indexDefault.clear();
    indexes.clear();
    findIndexSet(rule);

    List<Element> elements;
    if (beforeRule.isEmpty) {
      elements = temp.children.toList();
    } else {
      final rules = beforeRule.split('.');
      if (rules[0] == ':root' || rules[0] == 'root') {
        elements = [temp];
      } else if (rules[0] == 'children') {
        elements = temp.children.toList();
      } else if (rules[0] == 'class' && rules.length > 1) {
        final selector = '.${rules.sublist(1).join('.')}';
        elements = selector.contains(':') || selector.contains('[')
            ? selectWithSelfCompat(temp, selector)
            : _withSelfIf(
                temp,
                descendants: _below(temp, _classSelector(rules[1])),
                selfMatches: temp.classes.contains(rules[1]),
              );
      } else if (rules[0] == 'tag' && rules.length > 1) {
        final selector = rules.sublist(1).join('.');
        elements = selector.contains(':') || selector.contains('[')
            ? selectWithSelfCompat(temp, selector)
            : _withSelfIf(
                temp,
                descendants: _below(temp, rules[1]),
                selfMatches: temp.localName == rules[1],
              );
      } else if (rules[0] == 'id' && rules.length > 1) {
        // 同 Legado `Collector.collect(Evaluator.Id(…), temp)`：自己與底下每個
        // 同 ID 的都算（網站重複用同一個 ID 時不只第一個）。
        elements = _withSelfIf(
          temp,
          descendants: _elementsBelow(temp).where((el) => el.id == rules[1]),
          selfMatches: temp.id == rules[1],
        );
      } else if (rules[0] == 'text' && rules.length > 1) {
        // 同 Legado `getElementsContainingOwnText`：在自己的文字（ownText，
        // 幾段文字接起來、整理過空白）裡不分大小寫找。
        final needle = rules[1].toLowerCase();
        bool ownTextHas(Element el) =>
            jsoupOwnText(el).toLowerCase().contains(needle);
        elements = _withSelfIf(
          temp,
          descendants: _elementsBelow(temp).where(ownTextHas),
          selfMatches: ownTextHas(temp),
        );
      } else {
        try {
          elements = selectWithSelfCompat(temp, beforeRule);
        } catch (e) {
          elements = [];
        }
      }
    }

    final len = elements.length;
    if (len == 0) return [];

    final lastIndexes = indexDefault.isNotEmpty
        ? indexDefault.length - 1
        : indexes.length - 1;
    final indexSet = <int>{};

    if (indexes.isEmpty) {
      for (var i = lastIndexes; i >= 0; i--) {
        final it = indexDefault[i];
        if (it >= 0 && it < len) {
          indexSet.add(it);
        } else if (it < 0 && len >= -it) {
          indexSet.add(it + len);
        }
      }
    } else {
      for (var i = lastIndexes; i >= 0; i--) {
        final idx = indexes[i];
        if (idx is Triple) {
          var start = idx.first ?? 0;
          if (start < 0) start += len;
          var end = idx.second ?? (len - 1);
          if (end < 0) end += len;

          if ((start < 0 && end < 0) || (start >= len && end >= len)) continue;

          start = start.clamp(0, len - 1);
          end = end.clamp(0, len - 1);

          var step = idx.third;
          if (step == 0) step = 1;
          if (step < 0 && -step < len) step += len;
          if (step <= 0) step = 1;

          if (start <= end) {
            for (var j = start; j <= end; j += step) {
              indexSet.add(j);
            }
          } else {
            for (var j = start; j >= end; j -= step) {
              indexSet.add(j);
            }
          }
        } else if (idx is int) {
          final it = idx;
          if (it >= 0 && it < len) {
            indexSet.add(it);
          } else if (it < 0 && len >= -it) {
            indexSet.add(it + len);
          }
        }
      }
    }

    if (split == '!') {
      final result = <Element>[];
      for (var i = 0; i < len; i++) {
        if (!indexSet.contains(i)) {
          result.add(elements[i]);
        }
      }
      return result;
    } else if (split == '.') {
      final result = <Element>[];
      for (final idx in indexSet) {
        result.add(elements[idx]);
      }
      return result;
    } else {
      return elements;
    }
  }

  List<Element> _withSelfIf(
    Element temp, {
    required Iterable<Element> descendants,
    required bool selfMatches,
  }) {
    // 底下選出來的每個元素只有一次，也不會是起點自己。
    return [if (selfMatches) temp, ...descendants];
  }

  void findIndexSet(String rule) {
    final rus = rule.trim();
    final bracketMatch = RegExp(r'^(.*)\[(!?)([-\d:,\s]+)\]$').firstMatch(rus);
    if (bracketMatch != null) {
      beforeRule = bracketMatch.group(1)!.trim();
      split = bracketMatch.group(2) == '!' ? '!' : '.';
      final segments = bracketMatch.group(3)!.split(',');
      // Legado 從後往前讀索引、再從後往前取，結果照規則寫的順序；這裡從前往
      // 後讀，存成倒序，取的時候（同樣從後往前）才是規則寫的順序。
      final parsed = <dynamic>[];
      for (final rawSegment in segments) {
        final segment = rawSegment.trim();
        if (segment.isEmpty) {
          continue;
        }
        if (segment.contains(':')) {
          final parts = segment.split(':').map((e) => e.trim()).toList();
          int? parsePart(int index) =>
              index < parts.length && parts[index].isNotEmpty
              ? int.tryParse(parts[index])
              : null;
          parsed.add(
            Triple(
              parsePart(0),
              parsePart(1),
              parts.length > 2 ? (parsePart(2) ?? 1) : 1,
            ),
          );
        } else {
          final value = int.tryParse(segment);
          if (value != null) {
            parsed.add(value);
          }
        }
      }
      indexes.addAll(parsed.reversed);
      return;
    }

    var len = rus.length;
    var curMinus = false;
    final curList = <int?>[];
    var l = '';

    var head =
        rus.endsWith(']') && RegExp(r'\[(?:!?[-\d:,\s]+)\]\s*$').hasMatch(rus);

    if (head) {
      len--;
      while (len >= 0) {
        final rl = rus[len];
        if (rl == ' ' || rl == ']') {
          len--;
          continue;
        }

        if (_isDigit(rl)) {
          l = rl + l;
        } else if (rl == '-') {
          curMinus = true;
        } else {
          final curInt = l.isEmpty ? null : int.tryParse(curMinus ? '-$l' : l);
          if (rl == ':') {
            curList.add(curInt);
          } else {
            if (curList.isEmpty) {
              if (curInt == null && rl != '[') break;
              if (curInt != null) indexes.add(curInt);
            } else {
              indexes.add(
                Triple(
                  curInt,
                  curList.last,
                  curList.length == 2 ? (curList.first ?? 1) : 1,
                ),
              );
              curList.clear();
            }

            if (rl == '!') {
              split = '!';
              while (len > 0 && rus[len - 1] == ' ') {
                len--;
              }
            }

            if (rl == '[') {
              beforeRule = rus.substring(0, len);
              return;
            }

            if (rl != ',') break;
          }
          l = '';
          curMinus = false;
        }
        len--;
      }
    } else {
      while (len > 0) {
        len--;
        final rl = rus[len];
        if (rl == ' ') continue;

        if (_isDigit(rl)) {
          l = rl + l;
        } else if (rl == '-') {
          curMinus = true;
        } else {
          if (rl == '!' || rl == '.' || rl == ':') {
            final val = int.tryParse(curMinus ? '-$l' : l);
            if (val == null) {
              len++;
              break;
            }
            indexDefault.add(val);
            if (rl != ':') {
              split = rl;
              beforeRule = rus.substring(0, len);
              return;
            }
          } else {
            break;
          }
          l = '';
          curMinus = false;
        }
      }
    }
    split = ' ';
    beforeRule = rus;
  }

  bool _isDigit(String s) => RegExp(r'^\d$').hasMatch(s);
}

class Triple {
  final int? first;
  final int? second;
  final int third;
  Triple(this.first, this.second, this.third);
}

/// Jsoup 的 `Element.data()`：`<script>`、`<style>` 這類的內容。
String _elementData(Element element) {
  if (element.localName == 'script' || element.localName == 'style') {
    return element.text;
  }
  return element
      .querySelectorAll('script, style')
      .map((node) => node.text)
      .join();
}

/// `:has(…)` 的一組選擇器在 [element] 成不成立。
bool _hasGroup(Element element, _SelectorGroup group) {
  if (group.isEmpty) return false;
  // 開頭是關係的（`:has(> p a)` 是「直接子元素 p 裡有 a」）從 [element] 起算；
  // 其餘照 Jsoup `StructuralEvaluator.Has`：只看底下的元素，不算自己，整串
  // 選擇器以 [element] 為界，往上找祖先找到它就停（`div:has(section a)` 的
  // section 要在 div 裡）。
  final relation = group.first.combinator;
  return _Selection.run(
    element,
    () => switch (relation) {
      '+' || '~' => _followingSiblingsAndDescendants(element).any(
        (candidate) =>
            _matchesAnchoredPath(candidate, group, group.length - 1, element),
      ),
      _ => _elementsBelow(
        element,
      ).any((candidate) => _matchesGroup(candidate, group)),
    },
  );
}

/// [element] 符合 [group] 到第 [index] 段，第一段在 [anchor] 後面（`+`、`~`）。
bool _matchesAnchoredPath(
  Element element,
  _SelectorGroup group,
  int index,
  Element anchor,
) {
  if (!_matchesCompoundSelector(element, group[index].compound)) return false;
  final combinator = group[index].combinator ?? ' ';
  if (index == 0) {
    final distance = _distanceAfter(element, anchor);
    return distance != null && (combinator == '~' || distance == 1);
  }
  return _relatedElementsForCombinator(
    element,
    combinator,
  ).any((previous) => _matchesAnchoredPath(previous, group, index - 1, anchor));
}

Iterable<Element> _followingSiblingsAndDescendants(Element anchor) sync* {
  final siblings = _siblingsOf(anchor);
  if (siblings == null) return;
  for (final sibling in siblings.elements.skip(siblings.indexOf(anchor) + 1)) {
    yield sibling;
    yield* _elementsBelow(sibling);
  }
}

/// [element] 在 [anchor] 後面第幾個；不是它後面的兄弟時是 null。
int? _distanceAfter(Element element, Element anchor) {
  final parent = element.parentNode;
  if (parent == null || !identical(parent, anchor.parentNode)) return null;
  final siblings = _Selection.current.siblingsUnder(parent);
  final distance = siblings.indexOf(element) - siblings.indexOf(anchor);
  return distance > 0 ? distance : null;
}

/// Jsoup `StringUtil.isBlank`：只有空格、tab、換行、換頁、歸位。
final RegExp _jsoupBlank = RegExp(r'^[ \t\n\f\r]*$');
