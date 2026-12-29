import '../model/base.dart';

/// Select top element
XPathNode<T>? top<T>(XPathNode<T>? e) {
  if (e == null) return null;
  while (e!.parent != null) {
    e = e.parent!;
  }
  return e;
}

/// Selects all ancestors (parent, grandparent, etc.) of the current node
List<XPathNode<T>> ancestor<T>(XPathNode<T>? e) {
  final result = <XPathNode<T>>[];
  if (e == null) return result;
  var currentDom = e;

  while (currentDom.parent != null) {
    currentDom = currentDom.parent!;
    if (currentDom.name != null) {
      result.add(currentDom);
    }
  }
  return result;
}

/// Selects all ancestors (parent, grandparent, etc.) of the current node and the current node itself
List<XPathNode<T>> ancestorOrSelf<T>(XPathNode<T>? e) {
  if (e == null) return <XPathNode<T>>[];
  return <XPathNode<T>>[e, ...ancestor(e)];
}

/// Selects all children of the current node
List<XPathNode<T>> child<T>(XPathNode<T>? e) => e?.children ?? [];

/// Selects all descendants (children, grandchildren, etc.) of the current node
List<XPathNode<T>> descendant<T>(XPathNode<T>? e) {
  final result = <XPathNode<T>>[];
  if (e == null) return result;
  for (final child in e.children) {
    result.add(child);
    result.addAll(descendant(child));
  }
  return result;
}

/// Selects all descendants (children, grandchildren, etc.) of the current node and the current node itself
List<XPathNode<T>> descentOrSelf<T>(XPathNode<T>? e) {
  if (e == null) return <XPathNode<T>>[];
  return <XPathNode<T>>[e, ...descendant(e)];
}

/// Selects everything in the document after the closing tag of the current node
List<XPathNode<T>> following<T>(XPathNode<T> root, XPathNode<T>? e) {
  final result = <XPathNode<T>>[];
  var elementFound = false;

  void dfs(XPathNode<T> parent) {
    for (final child in parent.children) {
      if (child == e) {
        elementFound = true;
      }
      if (elementFound) {
        result.add(child);
      }
      dfs(child);
    }
  }

  dfs(root);
  return result;
}

/// Night Reader patch: the siblings are read from the parent once. Upstream
/// asked each node for the next one, and an HTML node finds it by searching
/// its parent from the start.
(List<XPathNode<T>>, int)? _siblings<T>(XPathNode<T>? e) {
  final siblings = e?.parent?.children;
  final index = siblings?.indexOf(e!) ?? -1;
  return index < 0 ? null : (siblings!, index);
}

/// Selects all siblings after the current node
List<XPathNode<T>> followingSibling<T>(XPathNode<T>? e) =>
    switch (_siblings(e)) {
      (final siblings, final index) => siblings.sublist(index + 1),
      null => [],
    };

/// Selects all siblings before the current node
List<XPathNode<T>> precedingSibling<T>(XPathNode<T>? e) =>
    switch (_siblings(e)) {
      (final siblings, final index) =>
        siblings.sublist(0, index).reversed.toList(),
      null => [],
    };

/// Night Reader patch: JsoupXpath `preceding`, the preceding siblings of the
/// node and of each of its ancestors, nearest first.
List<XPathNode<T>> preceding<T>(XPathNode<T>? e) {
  final result = <XPathNode<T>>[];
  if (e == null) return result;
  for (final parent in ancestor(e)) {
    result.addAll(precedingSibling(parent).where((n) => n.isElement));
  }
  result.addAll(precedingSibling(e).where((n) => n.isElement));
  return result;
}

/// Night Reader patch: the next element sibling of the node (JsoupXpath
/// `following-sibling-one`).
List<XPathNode<T>> followingSiblingOne<T>(XPathNode<T>? e) {
  for (final sibling in followingSibling(e)) {
    if (sibling.isElement) return [sibling];
  }
  return [];
}

/// Night Reader patch: the previous element sibling of the node (JsoupXpath
/// `preceding-sibling-one`).
List<XPathNode<T>> precedingSiblingOne<T>(XPathNode<T>? e) {
  for (final sibling in precedingSibling(e)) {
    if (sibling.isElement) return [sibling];
  }
  return [];
}
