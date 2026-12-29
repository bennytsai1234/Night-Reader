import 'dart:async';

import 'package:night_reader/core/utils/java_regexp.dart';
import 'package:night_reader/core/engine/parsers/jsoup_text.dart';
import 'package:html/dom.dart';

final Map<String, List<_SelectorSegment>> _selectorSegmentsCache = {};
final Map<String, _ParsedCompoundSelector> _compoundSelectorCache = {};

/// 這次選取從哪個元素開始，給 Jsoup 的 `:root` 用（`:has` 裡換成被檢查
/// 的那個元素，和 Jsoup 一樣）。
final Object _selectRootKey = Object();

Element? get _selectRoot => Zone.current[_selectRootKey] as Element?;

List<Element> querySelectorAllCompat(Element root, String selector) => runZoned(
  () => _querySelectorAllCompat(root, selector),
  zoneValues: {_selectRootKey: root},
);

/// Jsoup 的 `select`：範圍包含 [root] 自己（Legado 的 `@css:` 規則與規則
/// JS 裡的 `select` 都是）。
List<Element> selectWithSelfCompat(Element root, String selector) {
  final found = querySelectorAllCompat(root, selector);
  if (found.isNotEmpty && identical(found.first, root)) return found;
  if (!elementMatchesSelectorCompat(root, selector, root: root)) return found;
  return [root, ...found];
}

/// [element] 本身符不符合 [selector]（逗號分開的任一組）；不需要父節點，
/// 複製出來、還沒放進文件的元素也能比對。給 Jsoup 的 `is()` 與「選取包含
/// 起點自己」用。`:root` 是 [root]，沒給就是整棵樹的頂端（Jsoup 的 `is()`）。
bool elementMatchesSelectorCompat(
  Element element,
  String selector, {
  Element? root,
}) {
  final normalized = normalizeCssSelectorCompat(selector);
  if (_hasUnknownPseudo(normalized)) return false;
  var top = element;
  while (root == null && top.parent != null) {
    top = top.parent!;
  }
  return runZoned(
    () => _splitSelectorList(normalized).any(
      (group) =>
          group.trim().isNotEmpty &&
          _matchesSelectorAgainstElement(element, group.trim()),
    ),
    zoneValues: {_selectRootKey: root ?? top},
  );
}

List<Element> _querySelectorAllCompat(Element root, String selector) {
  final normalizedSelector = normalizeCssSelectorCompat(selector);
  if (_hasUnknownPseudo(normalizedSelector)) return [];
  if (_needsCompatSelector(normalizedSelector)) {
    return _querySelectorAllUnsupportedCompat(root, normalizedSelector);
  }
  try {
    final matches = root.querySelectorAll(normalizedSelector);
    if (_matchesSelectorAgainstElement(root, normalizedSelector) &&
        !matches.contains(root)) {
      return [root, ...matches];
    }
    return matches;
  } catch (_) {
    return _querySelectorAllUnsupportedCompat(root, normalizedSelector);
  }
}

bool matchesSelectorWithinParentCompat(Element temp, String selector) {
  final trimmed = selector.trim();
  if (_hasUnknownPseudo(trimmed)) return false;
  // 簡單選擇器直接比對元素本身。在父節點底下查出全部符合者再找自己，
  // 每次都要掃過所有兄弟節點；目錄頁的章節連結是同一層的上千個兄弟，
  // 逐章取值就成了平方級（3000 章 3 秒，直接比對 0.18 秒）。
  if (trimmed.isNotEmpty && trimmed != '*') {
    final direct = _matchesSimpleBaseSelectorDirectly(temp, trimmed);
    if (direct != null) return direct;
  }
  if (trimmed.isEmpty || trimmed == '*') {
    final parent = temp.parent;
    if (parent == null) return false;
    try {
      return querySelectorAllCompat(parent, trimmed).contains(temp);
    } catch (_) {
      return false;
    }
  }
  try {
    return _querySelectorAllFromContainer(
      temp.parentNode,
      trimmed,
    ).contains(temp);
  } catch (_) {
    return false;
  }
}

List<Element> _querySelectorAllUnsupportedCompat(
  Element root,
  String selector,
) {
  if (!_needsCompatSelector(selector)) {
    return [];
  }

  final matches = <Element>{};
  for (final group in _splitSelectorList(selector)) {
    final trimmed = group.trim();
    if (trimmed.isEmpty) continue;
    for (final element in _querySelectorGroupCompat(root, trimmed)) {
      matches.add(element);
    }
  }
  final ordered = <Element>[];
  if (_matchesSelectorAgainstElement(root, selector) &&
      matches.contains(root)) {
    ordered.add(root);
  }
  ordered.addAll(root.querySelectorAll('*').where(matches.contains));
  return ordered;
}

/// 這版 Jsoup 只接受能解析的條件。瀏覽器支援的 :link 等條件會另有
/// 意義，不能交給它猜。逗號分組和 :not 裡有一處無效，整條都不取。
bool _hasUnknownPseudo(String selector) {
  if (!selector.contains(':')) return false;
  for (final group in _splitSelectorList(selector)) {
    for (final segment in _selectorSegmentsFor(group)) {
      final parsed = _parsedCompoundSelectorFor(segment.compound);
      final base = parsed.baseSelector;
      final nesting = _SelectorNesting();
      for (var i = 0; i < base.length; i++) {
        if (nesting.takes(base, i) || !nesting.isTopLevel) continue;
        if (base[i] == ':' && !_isEscaped(base, i)) return true;
      }
      if (parsed.hasSelectors.any(_hasUnknownPseudo) ||
          parsed.notSelectors.any(_hasUnknownPseudo)) {
        return true;
      }
    }
  }
  return false;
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

List<Element> _querySelectorGroupCompat(Element root, String selector) {
  final segments = _selectorSegmentsFor(selector);
  if (segments.isEmpty) return [];

  final tail = _parsedCompoundSelectorFor(segments.last.compound);
  final baseSelector = normalizeCssSelectorCompat(tail.baseSelector);

  List<Element> candidates;
  if (baseSelector.isEmpty || baseSelector == '*') {
    candidates = root.querySelectorAll('*');
  } else {
    try {
      // 屬性相等照 Jsoup 不分大小寫，瀏覽器的選擇器分大小寫，選出的候選
      // 會少：有屬性相等時自己逐一比對。
      candidates = _hasExactAttributeSelector(baseSelector)
          ? _fallbackCandidatesForBaseSelector(root, baseSelector)
          : root.querySelectorAll(baseSelector);
    } catch (_) {
      candidates = _fallbackCandidatesForBaseSelector(root, baseSelector);
    }
  }

  return candidates
      .where((element) => _matchesSelectorAgainstElement(element, selector))
      .toList();
}

List<Element> _fallbackCandidatesForBaseSelector(
  Element root,
  String baseSelector,
) {
  final candidates = <Element>[];
  if (_matchesBaseSelector(root, baseSelector)) {
    candidates.add(root);
  }
  candidates.addAll(
    root
        .querySelectorAll('*')
        .where((element) => _matchesBaseSelector(element, baseSelector)),
  );
  return candidates;
}

bool _matchesSelectorAgainstElement(Element element, String selector) {
  final segments = _selectorSegmentsFor(selector);
  if (segments.isEmpty) return false;
  return _matchesSelectorPathFrom(element, segments, segments.length - 1);
}

bool _matchesSelectorPathFrom(
  Element element,
  List<_SelectorSegment> segments,
  int index,
) {
  if (!_matchesCompoundSelector(element, segments[index].compound)) {
    return false;
  }
  if (index == 0) return true;

  final combinator = segments[index].combinator ?? ' ';
  for (final previous in _relatedElementsForCombinator(element, combinator)) {
    if (_matchesSelectorPathFrom(previous, segments, index - 1)) {
      return true;
    }
  }
  return false;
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
    case '+':
      final sibling = element.previousElementSibling;
      if (sibling != null) yield sibling;
      return;
    case '~':
      var sibling = element.previousElementSibling;
      while (sibling != null) {
        yield sibling;
        sibling = sibling.previousElementSibling;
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

bool _matchesCompoundSelector(Element element, String compound) {
  final parsed = _parsedCompoundSelectorFor(compound);
  if (!_matchesBaseSelector(element, parsed.baseSelector)) {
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
    if (!parsed.containsValues.every(
      (value) => lower.contains(value.toLowerCase()),
    )) {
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
    if (!parsed.containsOwnValues.every(
      (value) => lower.contains(value.toLowerCase()),
    )) {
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
    if (!parsed.containsDataValues.every(
      (value) => data.contains(value.toLowerCase()),
    )) {
      return false;
    }
  }
  for (final hasSelector in parsed.hasSelectors) {
    // 逗號分開的幾組，有一組成立就算。
    final groups = _splitSelectorList(hasSelector)
        .map((group) => group.trim())
        .where((group) => group.isNotEmpty);
    if (!groups.any((group) => _hasGroup(element, group))) return false;
  }
  for (final notSelector in parsed.notSelectors) {
    final groups = _splitSelectorList(notSelector);
    if (groups.any(
      (group) =>
          group.trim().isNotEmpty &&
          _matchesSelectorAgainstElement(element, group.trim()),
    )) {
      return false;
    }
  }
  for (final pseudo in parsed.structuralPseudos) {
    if (!_matchesStructuralPseudo(element, pseudo)) {
      return false;
    }
  }
  return true;
}

bool _matchesBaseSelector(Element element, String selector) {
  final trimmed = selector.trim();
  if (trimmed.isEmpty || trimmed == '*') {
    return true;
  }
  final directMatch = _matchesSimpleBaseSelectorDirectly(element, trimmed);
  if (directMatch != null) {
    return directMatch;
  }
  // 已經在逐一比對候選。只用套件查剩下的條件，不能把同一條規則
  // 再交回相容查詢，否則它會從父節點找到自己，一直繞回這裡。
  try {
    final query = normalizeCssSelectorCompat(trimmed);
    return switch (element.parentNode) {
      Element parent => parent.querySelectorAll(query).contains(element),
      Document parent => parent.querySelectorAll(query).contains(element),
      _ => false,
    };
  } catch (_) {
    return false;
  }
}

bool? _matchesSimpleBaseSelectorDirectly(Element element, String selector) {
  final extracted = _extractExactAttributeSelectors(selector);
  final normalizedSelector = extracted.baseSelector;

  final match = RegExp(r'^([a-zA-Z][\w-]*)?(#[\w-]+)?((?:\.[\w-]+)*)$')
      .firstMatch(normalizedSelector);
  if (match == null) {
    if (extracted.attributeSelectors.isEmpty) return null;
    // 只拆同一個元素的條件。屬性值裡的 https:、空格、加號或逗號
    // 都是值的一部分，不能讓前面的等值條件退回區分大小寫的查詢。
    final nesting = _SelectorNesting();
    for (var i = 0; i < selector.length; i++) {
      if (nesting.takes(selector, i) || !nesting.isTopLevel) continue;
      if (':>+~,'.contains(selector[i]) || _isWhitespace(selector[i])) {
        return null;
      }
    }
    // 中文類別、*、[href] 等剩下的條件另外比，屬性相等仍照 Jsoup
    // 忽略大小寫。只有確實拿掉了條件才繼續。
    return _matchesExactAttributes(element, extracted.attributeSelectors) &&
        _matchesBaseSelector(element, normalizedSelector);
  }

  final tag = match.group(1);
  final idToken = match.group(2);
  final classToken = match.group(3) ?? '';

  if (tag != null && element.localName != tag.toLowerCase()) {
    return false;
  }
  if (idToken != null && element.id != idToken.substring(1)) {
    return false;
  }
  if (classToken.isNotEmpty) {
    final classes = classToken
        .split('.')
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    for (final className in classes) {
      if (!element.classes.contains(className)) {
        return false;
      }
    }
  }
  return _matchesExactAttributes(element, extracted.attributeSelectors);
}

/// Jsoup `AttributeWithValue`：有這個屬性，值去掉頭尾空白後不分大小寫相等。
bool _matchesExactAttributes(
  Element element,
  List<_AttributeExactSelector> attributes,
) {
  for (final attribute in attributes) {
    final value = element.attributes[attribute.name];
    if (value == null ||
        value.trim().toLowerCase() != attribute.value.trim().toLowerCase()) {
      return false;
    }
  }
  return true;
}

List<Element> _querySelectorAllFromContainer(Node? container, String selector) {
  if (container is Element) {
    return querySelectorAllCompat(container, selector);
  }
  if (container is Document) {
    final normalizedSelector = normalizeCssSelectorCompat(selector);
    try {
      return container.querySelectorAll(normalizedSelector);
    } catch (_) {
      if (_needsCompatSelector(normalizedSelector)) {
        return _querySelectorAllUnsupportedCompat(
          container.documentElement!,
          normalizedSelector,
        );
      }
      return [];
    }
  }
  return [];
}

List<String> _splitSelectorList(String selector) {
  return _splitSelectorAtTopLevel(selector, ',');
}

List<_SelectorSegment> _selectorSegmentsFor(String selector) {
  return _selectorSegmentsCache.putIfAbsent(
    selector,
    () => List.unmodifiable(_parseSelectorSegments(selector)),
  );
}

_ParsedCompoundSelector _parsedCompoundSelectorFor(String compound) {
  return _compoundSelectorCache.putIfAbsent(
    compound,
    () => _parseCompoundSelector(compound),
  );
}

List<_SelectorSegment> _parseSelectorSegments(String selector) {
  final segments = <_SelectorSegment>[];
  final current = StringBuffer();
  final nesting = _SelectorNesting();
  String? combinator;

  void flushCurrent() {
    final compound = current.toString().trim();
    if (compound.isEmpty) return;
    segments.add(_SelectorSegment(compound: compound, combinator: combinator));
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
        combinator = char;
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
  final hasSelectors = <String>[];
  final notSelectors = <String>[];
  final structuralPseudos = <_StructuralPseudo>[];

  final nesting = _SelectorNesting();
  for (var i = 0; i < compound.length; i++) {
    if (nesting.takes(compound, i) ||
        !nesting.isTopLevel ||
        compound[i] != ':' ||
        _isEscaped(compound, i)) {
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
              : pseudo.argument.replaceAllMapped(
                  RegExp(r'\\(.)', dotAll: true),
                  (m) => m[1]!,
                ),
        );
      }
    } else if (pseudo.name == ':contains') {
      final value = _normalizeContainsNeedle(pseudo.argument);
      if (value.isNotEmpty) containsValues.add(value);
    } else if (pseudo.name == ':containsOwn') {
      final value = _normalizeContainsNeedle(pseudo.argument);
      if (value.isNotEmpty) containsOwnValues.add(value);
    } else if (pseudo.name == ':containsData') {
      final value = _normalizeContainsNeedle(pseudo.argument);
      if (value.isNotEmpty) containsDataValues.add(value);
    } else if (pseudo.name == ':matches') {
      matchesPatterns.add(
        javaRegExp(_normalizeContainsNeedle(pseudo.argument)),
      );
    } else if (pseudo.name == ':matchesOwn') {
      matchesOwnPatterns.add(
        javaRegExp(_normalizeContainsNeedle(pseudo.argument)),
      );
    } else if (pseudo.name == ':lt' || pseudo.name == ':gt') {
      structuralPseudos.add(
        _StructuralPseudo.withArgument(pseudo.name, pseudo.argument.trim()),
      );
    } else if (pseudo.name == ':has') {
      if (pseudo.argument.trim().isNotEmpty) {
        hasSelectors.add(pseudo.argument.trim());
      }
    } else if (pseudo.name == ':not') {
      if (pseudo.argument.trim().isNotEmpty) {
        notSelectors.add(pseudo.argument.trim());
      }
    } else if (pseudo.name == ':eq') {
      structuralPseudos.add(_StructuralPseudo.eq(pseudo.argument.trim()));
    } else if (pseudo.name == ':nth-child') {
      structuralPseudos.add(_StructuralPseudo.nthChild(pseudo.argument.trim()));
    } else if (pseudo.name == ':nth-last-child') {
      structuralPseudos.add(
        _StructuralPseudo.nthLastChild(pseudo.argument.trim()),
      );
    } else if (pseudo.name == ':nth-of-type') {
      structuralPseudos.add(
        _StructuralPseudo.nthOfType(pseudo.argument.trim()),
      );
    } else if (pseudo.name == ':nth-last-of-type') {
      structuralPseudos.add(
        _StructuralPseudo.nthLastOfType(pseudo.argument.trim()),
      );
    }
    i = pseudo.endIndex;
  }

  final extracted = _extractRegexAttributeSelectors(base.toString().trim());

  return _ParsedCompoundSelector(
    baseSelector: extracted.baseSelector,
    attributeRegexes: extracted.attributeRegexes,
    containsValues: containsValues,
    containsOwnValues: containsOwnValues,
    containsDataValues: containsDataValues,
    wholeText: wholeText,
    wholeOwnText: wholeOwnText,
    matchesPatterns: matchesPatterns,
    matchesOwnPatterns: matchesOwnPatterns,
    hasSelectors: hasSelectors,
    notSelectors: notSelectors,
    structuralPseudos: structuralPseudos,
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
  var depth = 1;
  String? quote;
  for (var i = openParenIndex + 1; i < input.length; i++) {
    final char = input[i];
    if (quote != null) {
      if (char == quote && !_isEscaped(input, i)) {
        quote = null;
      }
      continue;
    }
    if (_isEscaped(input, i)) continue;
    if (char == '"' || char == "'") {
      quote = char;
      continue;
    }
    if (char == '(') {
      depth++;
    } else if (char == ')') {
      depth--;
      if (depth == 0) return i;
    }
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

  bool get isTopLevel => _parens == 0 && _brackets == 0;

  /// 第 [i] 個字是引號裡的字、引號或括號：記下來，這個字照原樣留著。
  bool takes(String input, int i) {
    final char = input[i];
    if (_quote != null) {
      if (char == _quote && !_isEscaped(input, i)) _quote = null;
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

bool _isEscaped(String input, int index) {
  var backslashes = 0;
  for (var i = index - 1; i >= 0 && input[i] == r'\'; i--) {
    backslashes++;
  }
  return backslashes.isOdd;
}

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
    attributeSelectors.add(_AttributeExactSelector(name: name, value: value));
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

class _SelectorSegment {
  final String compound;
  final String? combinator;

  const _SelectorSegment({required this.compound, required this.combinator});
}

extension on List<Pattern> {
  bool matches(String text) => every((pattern) => text.contains(pattern));
}

class _ParsedCompoundSelector {
  final String baseSelector;
  final List<_AttributeRegexSelector> attributeRegexes;
  final List<String> containsValues;
  final List<String> containsOwnValues;
  final List<String> containsDataValues;
  final List<Pattern> wholeText;
  final List<Pattern> wholeOwnText;
  final List<RegExp> matchesPatterns;
  final List<RegExp> matchesOwnPatterns;
  final List<String> hasSelectors;
  final List<String> notSelectors;
  final List<_StructuralPseudo> structuralPseudos;

  const _ParsedCompoundSelector({
    required this.baseSelector,
    required this.attributeRegexes,
    required this.containsValues,
    required this.containsOwnValues,
    required this.containsDataValues,
    required this.wholeText,
    required this.wholeOwnText,
    required this.matchesPatterns,
    required this.matchesOwnPatterns,
    required this.hasSelectors,
    required this.notSelectors,
    required this.structuralPseudos,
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

  const _StructuralPseudo(this.name) : argument = null;

  const _StructuralPseudo.eq(this.argument) : name = ':eq';
  const _StructuralPseudo.withArgument(this.name, this.argument);
  const _StructuralPseudo.nthChild(this.argument) : name = ':nth-child';
  const _StructuralPseudo.nthLastChild(this.argument)
    : name = ':nth-last-child';
  const _StructuralPseudo.nthOfType(this.argument) : name = ':nth-of-type';
  const _StructuralPseudo.nthLastOfType(this.argument)
    : name = ':nth-last-of-type';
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
      final index = int.tryParse(pseudo.argument ?? '');
      return index != null && _elementIndex(element) == index;
    case ':lt':
      final index = int.tryParse(pseudo.argument ?? '');
      return index != null && _elementIndex(element) < index;
    case ':gt':
      final index = int.tryParse(pseudo.argument ?? '');
      return index != null && _elementIndex(element) > index;
    case ':only-child':
      return (element.parent?.children.length ?? 1) == 1;
    case ':only-of-type':
      return _sameTypeSiblings(element).length == 1;
    case ':root':
      // Jsoup：這次選取的起點（從文件選是 <html>）。
      final root = _selectRoot;
      if (root == null) {
        return element.parent == null || element.localName == 'html';
      }
      return identical(element, root);
    case ':empty':
      // Jsoup 1.16.2 IsEmpty：照順序看，註解跳過；碰到的第一個文字節點是
      // 空白就算空（後面還有元素也一樣），碰到元素就不是。
      for (final node in element.nodes) {
        if (node is Text) return _jsoupBlank.hasMatch(node.data);
        if (node is! Comment) return false;
      }
      return true;
    case ':nth-child':
      return _matchesNthExpression(_elementIndex(element) + 1, pseudo.argument);
    case ':nth-last-child':
      return _matchesNthExpression(
        _elementIndexFromEnd(element) + 1,
        pseudo.argument,
      );
    case ':nth-of-type':
      return _matchesNthExpression(_typeIndex(element) + 1, pseudo.argument);
    case ':nth-last-of-type':
      return _matchesNthExpression(
        _typeIndexFromEnd(element) + 1,
        pseudo.argument,
      );
    default:
      return true;
  }
}

int _elementIndex(Element element) {
  final parent = element.parent;
  if (parent == null) return 0;
  return parent.children.indexOf(element);
}

int _elementIndexFromEnd(Element element) {
  final parent = element.parent;
  if (parent == null) return 0;
  final siblings = parent.children;
  final index = siblings.indexOf(element);
  return index == -1 ? 0 : siblings.length - index - 1;
}

int _typeIndex(Element element) {
  final siblings = _sameTypeSiblings(element);
  return siblings.indexOf(element);
}

int _typeIndexFromEnd(Element element) {
  final siblings = _sameTypeSiblings(element);
  final index = siblings.indexOf(element);
  return index == -1 ? 0 : siblings.length - index - 1;
}

List<Element> _sameTypeSiblings(Element element) {
  final parent = element.parent;
  if (parent == null) return [element];
  final localName = element.localName;
  return parent.children
      .where((child) => child.localName == localName)
      .toList();
}

bool _matchesNthExpression(int index1Based, String? expression) {
  if (expression == null) return false;
  final normalized = expression.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  if (normalized.isEmpty) return false;
  if (normalized == 'odd') return index1Based.isOdd;
  if (normalized == 'even') return index1Based.isEven;

  final direct = int.tryParse(normalized);
  if (direct != null) return index1Based == direct;

  final match = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(normalized);
  if (match == null) return false;

  final aToken = match.group(1) ?? '';
  final bToken = match.group(2);
  final a = aToken.isEmpty || aToken == '+'
      ? 1
      : aToken == '-'
      ? -1
      : int.tryParse(aToken);
  final b = bToken == null ? 0 : int.tryParse(bToken);
  if (a == null || b == null) return false;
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
      elements = temp.children;
    } else {
      final rules = beforeRule.split('.');
      if (rules[0] == ':root' || rules[0] == 'root') {
        elements = [temp];
      } else if (rules[0] == 'children') {
        elements = temp.children;
      } else if (rules[0] == 'class' && rules.length > 1) {
        final selector = '.${rules.sublist(1).join('.')}';
        elements = _withSelfIf(
          temp,
          descendants: selector.contains(':') || selector.contains('[')
              ? querySelectorAllCompat(temp, selector)
              : temp.getElementsByClassName(rules[1]),
          selfMatches: selector.contains(':') || selector.contains('[')
              ? matchesSelectorWithinParentCompat(temp, selector)
              : temp.classes.contains(rules[1]),
        );
      } else if (rules[0] == 'tag' && rules.length > 1) {
        final selector = rules.sublist(1).join('.');
        elements = _withSelfIf(
          temp,
          descendants: selector.contains(':') || selector.contains('[')
              ? querySelectorAllCompat(temp, selector)
              : temp.getElementsByTagName(rules[1]),
          selfMatches: selector.contains(':') || selector.contains('[')
              ? matchesSelectorWithinParentCompat(temp, selector)
              : temp.localName == rules[1],
        );
      } else if (rules[0] == 'id' && rules.length > 1) {
        // 同 Legado `Collector.collect(Evaluator.Id(…), temp)`：自己與底下每個
        // 同 ID 的都算（網站重複用同一個 ID 時不只第一個）。
        elements = _withSelfIf(
          temp,
          descendants: temp
              .querySelectorAll('*')
              .where((el) => el.id == rules[1]),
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
          descendants: temp.querySelectorAll('*').where(ownTextHas),
          selfMatches: ownTextHas(temp),
        );
      } else {
        try {
          elements = _withSelfIf(
            temp,
            descendants: querySelectorAllCompat(temp, beforeRule),
            selfMatches: matchesSelectorWithinParentCompat(temp, beforeRule),
          );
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
    final results = <Element>[];
    if (selfMatches) {
      results.add(temp);
    }
    for (final element in descendants) {
      if (!results.contains(element)) {
        results.add(element);
      }
    }
    return results;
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

/// `:has(> …)`、`:has(+ …)`、`:has(~ …)`：[selector] 的第一段要和 [anchor]
/// 有 [combinator] 的關係，後面照一般的鏈比對。
/// `:has(…)` 的一組選擇器在 [element] 成不成立。
bool _hasGroup(Element element, String group) {
  final relative = RegExp(r'^([>+~])\s*').firstMatch(group);
  if (relative != null) {
    // Jsoup 的相對選擇器：:has(> p a) 是「直接子元素 p 裡有 a」。
    return runZoned(
      () => _hasRelative(
        element,
        relative.group(1)!,
        group.substring(relative.end),
      ),
      zoneValues: {_selectRootKey: element},
    );
  }
  // Jsoup `StructuralEvaluator.Has`：只看底下的元素，不算自己；整串選擇器
  // 以 [element] 為界，往上找祖先找到它就停（`div:has(section a)` 的
  // section 要在 div 裡）。
  final segments = _selectorSegmentsFor(group);
  if (segments.isEmpty) return false;
  return runZoned(
    () => element
        .querySelectorAll('*')
        .any(
          (candidate) =>
              _matchesWithin(candidate, segments, segments.length - 1, element),
        ),
    zoneValues: {_selectRootKey: element},
  );
}

/// [element] 符合 [segments] 到第 [index] 段，往前找的元素都在 [root] 裡
/// （可以是 [root] 自己）。
bool _matchesWithin(
  Element element,
  List<_SelectorSegment> segments,
  int index,
  Element root,
) {
  if (!_matchesCompoundSelector(element, segments[index].compound)) {
    return false;
  }
  if (index == 0) return true;
  // 再往前的元素（root 的祖先、兄弟）在 root 外面。
  if (identical(element, root)) return false;
  final combinator = segments[index].combinator ?? ' ';
  for (final previous in _relatedElementsForCombinator(element, combinator)) {
    if (_matchesWithin(previous, segments, index - 1, root)) return true;
    if (identical(previous, root)) break;
  }
  return false;
}

bool _hasRelative(Element anchor, String combinator, String selector) {
  final segments = _selectorSegmentsFor(selector);
  if (segments.isEmpty) return false;
  final Iterable<Element> candidates = switch (combinator) {
    '>' => anchor.querySelectorAll('*'),
    _ => _followingSiblingsAndDescendants(anchor),
  };
  return candidates.any(
    (candidate) => _matchesAnchoredPath(
      candidate,
      segments,
      segments.length - 1,
      anchor,
      combinator,
    ),
  );
}

bool _matchesAnchoredPath(
  Element element,
  List<_SelectorSegment> segments,
  int index,
  Element anchor,
  String anchorCombinator,
) {
  if (!_matchesCompoundSelector(element, segments[index].compound)) {
    return false;
  }
  if (index == 0) {
    return switch (anchorCombinator) {
      '>' => identical(element.parent, anchor),
      '+' => identical(element.previousElementSibling, anchor),
      _ => _isFollowingSibling(element, anchor),
    };
  }
  final combinator = segments[index].combinator ?? ' ';
  for (final previous in _relatedElementsForCombinator(element, combinator)) {
    if (_matchesAnchoredPath(
      previous,
      segments,
      index - 1,
      anchor,
      anchorCombinator,
    )) {
      return true;
    }
  }
  return false;
}

Iterable<Element> _followingSiblingsAndDescendants(Element anchor) sync* {
  var sibling = anchor.nextElementSibling;
  while (sibling != null) {
    yield sibling;
    yield* sibling.querySelectorAll('*');
    sibling = sibling.nextElementSibling;
  }
}

bool _isFollowingSibling(Element element, Element anchor) {
  var previous = element.previousElementSibling;
  while (previous != null) {
    if (identical(previous, anchor)) return true;
    previous = previous.previousElementSibling;
  }
  return false;
}

/// Jsoup `StringUtil.isBlank`：只有空格、tab、換行、換頁、歸位。
final RegExp _jsoupBlank = RegExp(r'^[ \t\n\f\r]*$');
