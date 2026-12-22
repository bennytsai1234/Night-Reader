import 'package:flutter/material.dart';

import 'book_open_route.dart';

/// App 最外層 Navigator 上開著哪些頁面、正在看哪一本書：從外面要換書時
/// （桌面捷徑）照它離開手上那本。有變動時通知。
class OpenBookRoutes extends NavigatorObserver with ChangeNotifier {
  final List<Route<dynamic>> _routes = [];

  /// 最上面的那一頁（含提示框與面板）。
  Route<dynamic>? get top => _routes.lastOrNull;

  /// 正在看的書；上面可能還蓋著設定、書籍詳情這類頁面。
  BookOpenRoute? get reading => _routes.whereType<BookOpenRoute>().lastOrNull;

  /// 還開著；開始離開（返回動畫）就不算。
  bool contains(Route<dynamic> route) => _routes.contains(route);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // Navigator 重新建立時，舊的那些頁面不會一頁一頁通知。
    if (previousRoute == null) _routes.clear();
    _routes.add(route);
    notifyListeners();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0) _routes.removeAt(index);
    if (newRoute != null) {
      _routes.insert(index >= 0 ? index : _routes.length, newRoute);
    }
    notifyListeners();
  }

  void _remove(Route<dynamic> route) {
    if (_routes.remove(route)) notifyListeners();
  }
}

final OpenBookRoutes openBookRoutes = OpenBookRoutes();
