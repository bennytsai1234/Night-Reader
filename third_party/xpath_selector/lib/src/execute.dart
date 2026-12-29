import 'package:xpath_selector/src/utils/dom_selector.dart';
import 'package:xpath_selector/src/selector.dart';
import 'model/base.dart';
import 'expression.dart';

List<XPathNode<T>> execute<T>({
  required List<Selector> selectorList,
  required XPathNode<T> element,
}) {
  var tmp = <XPathNode<T>>[element];

  // Night Reader patch: results are collected in insertion-ordered sets and
  // filtered into new lists. Upstream searched the whole list before adding
  // each node, which is quadratic on a contents page with thousands of links.
  for (final selector in selectorList) {
    final matched = <XPathNode<T>>{};
    for (final element in tmp) {
      for (final from in _matchSelectPath<T>(selector, element)) {
        var nodes = [
          for (final node in _matchAxis<T>(selector, from))
            if (_matchSelector(selector: selector, element: node)) node,
        ];
        for (final predicate in selector.axes.predicate) {
          nodes = [
            for (var i = 0; i < nodes.length; i++)
              if (_matchPredicates(
                element: nodes[i],
                position: i,
                length: nodes.length,
                predicate: predicate,
              ))
                nodes[i],
          ];
        }
        matched.addAll(nodes);
      }
    }
    tmp = matched.toList();
  }
  return tmp;
}

/// Get element by path
List<XPathNode<T>> _matchSelectPath<T>(Selector selector, XPathNode<T> node) =>
    switch (selector.selectorType) {
      SelectorType.descendant => descentOrSelf<T>(node),
      SelectorType.self => [node],
    };

/// Get element by Axis
Iterable<XPathNode<T>> _matchAxis<T>(Selector selector, XPathNode<T> node) =>
    switch (selector.axes.axis) {
      AxesAxis.child || null => node.children,
      AxesAxis.ancestor => ancestor(node),
      AxesAxis.ancestorOrSelf => ancestorOrSelf(node),
      AxesAxis.descendant => descendant(node),
      AxesAxis.descendantOrSelf => descentOrSelf(node),
      AxesAxis.following => following(top(node) ?? node, node),
      AxesAxis.parent => [if (node.parent case final parent?) parent],
      AxesAxis.followingSibling => followingSibling(node),
      AxesAxis.precedingSibling => precedingSibling(node),
      AxesAxis.attribute || AxesAxis.self => [node],
      AxesAxis.preceding => preceding(node).toSet(),
      AxesAxis.followingSiblingOne => followingSiblingOne(node),
      AxesAxis.precedingSiblingOne => precedingSiblingOne(node),
    };

/// Is element match [Selector]'s [selector.axes.nodeTest] and [predicate]
bool _matchSelector({
  required Selector selector,
  required XPathNode element,
}) {
  if (selector.attr != null) return true;
  if (selector.axes.axis == AxesAxis.attribute) return true;

  // node-test
  final nodeTest = selector.axes.nodeTest;

  if (nodeTest != 'node()') {
    if (!element.isElement) return false;
    if (nodeTest != '*' && element.name?.qualified != nodeTest) return false;
  }
  return true;
}

/// Is element match [selector.axes.predicate]
///
/// Night Reader patch: the predicate is evaluated as an expression
/// ([evaluateExpression], JsoupXpath 2.5.3). A number is a position among
/// the nodes being filtered, counted from the end when negative (`[-1]` is
/// the last, JsoupXpath); anything else holds when it is true or not empty.
bool _matchPredicates({
  required XPathNode element,
  required int position,
  required int length,
  required String predicate,
}) {
  final value = evaluateExpression(
    predicate,
    XContext(element, position: position + 1, size: length),
  );
  if (value is XNumber) {
    if (!value.value.isFinite) return false;
    var index = value.value.toInt();
    if (index < 0) index = length + index + 1;
    return index == position + 1;
  }
  return value.asBool;
}
