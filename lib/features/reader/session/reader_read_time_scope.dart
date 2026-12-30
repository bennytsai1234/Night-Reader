import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/screen/frame_pieces.dart';
import 'package:night_reader/features/reader/session/reader_read_time_controller.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';

class ReaderReadTimeScope extends StatefulWidget {
  const ReaderReadTimeScope({
    super.key,
    required this.book,
    required this.child,
  });

  final Book book;
  final Widget child;

  static ReaderReadTimeController? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<_ReaderReadTimeScopeState>()?._controller;

  /// 地圖和正文在同一個頁面，路由看不出正文已被蓋住。
  static void coverWithMap(BuildContext context, bool covered) {
    final scope = context.findAncestorStateOfType<_ReaderReadTimeScopeState>();
    if (scope == null || scope._mapOpen == covered) return;
    scope._mapOpen = covered;
    scope._syncTimer();
  }

  @override
  State<ReaderReadTimeScope> createState() => _ReaderReadTimeScopeState();
}

class _ReaderReadTimeScopeState extends State<ReaderReadTimeScope>
    with WidgetsBindingObserver, RouteAware {
  late final ReaderReadTimeController _controller;
  ModalRoute<void>? _observedRoute;
  bool _routeVisible = true;
  bool _mapOpen = false;
  bool _appInForeground = true;

  /// 推入的第一格只換頁，閱讀頁（文字、漫畫）下一格才建：建它的控制器、讀
  /// 設定與開書的準備和換頁擠在同一格會超過上限（[FramePieces.enter]）。
  final FramePieces _built = FramePieces(1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 鎖的畫面蓋著時不算在讀（ADR 0083）。
    AppLock.instance.lockState.addListener(_syncTimer);
    _appInForeground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final book = widget.book;
    _controller = ReaderReadTimeController(
      // 書架上的書照資料庫裡現在的書名（可能在書籍詳情改過）；不在資料庫
      // 的書照開書時的書名。漫畫、有聲帶類別前綴（ADR 0053）。
      bookName: () async =>
          (await getIt<BookDao>().getByUrl(book.bookUrl))?.recordName ??
          book.recordName,
      readRecordDao: getIt<ReadRecordDao>(),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of<void>(context);
    if (route != null && !identical(route, _observedRoute)) {
      if (_observedRoute != null) {
        appRouteObserver.unsubscribe(this);
      }
      _observedRoute = route;
      _routeVisible = route.isCurrent;
      appRouteObserver.subscribe(this, route);
    }
    _syncTimer();
    _built.enter(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appInForeground = state == AppLifecycleState.resumed;
    _syncTimer();
  }

  @override
  void didPush() {
    _routeVisible = true;
    _syncTimer();
  }

  @override
  void didPushNext() {
    _routeVisible = false;
    _syncTimer();
  }

  @override
  void didPopNext() {
    _routeVisible = true;
    _syncTimer();
  }

  @override
  void didPop() {
    _routeVisible = false;
    _syncTimer();
  }

  void _syncTimer() {
    if (_appInForeground &&
        !_mapOpen &&
        _routeVisible &&
        !AppLock.instance.lockState.value.covering) {
      _controller.start();
    } else {
      unawaited(_controller.stop());
    }
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    AppLock.instance.lockState.removeListener(_syncTimer);
    unawaited(_controller.close());
    _built.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FramePiece(index: 1, built: _built, child: widget.child);
}
