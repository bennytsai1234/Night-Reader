import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 主頁的分頁：和 [PageView] 一樣左右滑、一次停在一頁，差在去過的分頁不拆下來。
///
/// [PageView] 只留畫面上的那一頁，換分頁時離開的整頁拆下、要去的整頁接回，
/// 兩頁有底色的東西全部重畫，讀屏資料整頁重算，全落在點下去的那一格；連點分頁
/// 時前一段還在播，就掉幀（ADR 0018）。
///
/// 沒露出來的分頁不畫、不進讀屏，動畫停著；第一次露出來之前不建。
class TabPages extends StatefulWidget {
  const TabPages({
    super.key,
    required this.controller,
    required this.onPageChanged,
    required this.children,
    this.physics,
  });

  final PageController controller;
  final ScrollPhysics? physics;

  /// 畫面正中的分頁變了。
  final ValueChanged<int> onPageChanged;
  final List<Widget> children;

  @override
  State<TabPages> createState() => _TabPagesState();
}

class _TabPagesState extends State<TabPages> {
  late int _reported = widget.controller.initialPage;

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification is! ScrollUpdateNotification) {
      return false;
    }
    final page = (notification.metrics as PageMetrics).page!.round();
    if (page != _reported) {
      _reported = page;
      widget.onPageChanged(page);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final direction = textDirectionToAxisDirection(Directionality.of(context));
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      // 不用 [PageView]：它留住旁邊的頁時，會一併讓讀屏滑過頁尾就自動換頁。
      child: Scrollable(
        axisDirection: direction,
        controller: widget.controller,
        physics: const PageScrollPhysics().applyTo(widget.physics),
        scrollBehavior: ScrollConfiguration.of(context)
            .copyWith(scrollbars: false),
        viewportBuilder: (context, position) => Viewport(
          axisDirection: direction,
          offset: position,
          scrollCacheExtent: ScrollCacheExtent.viewport(
            (widget.children.length - 1).toDouble(),
          ),
          slivers: [
            SliverFillViewport(
              delegate: SliverChildListDelegate([
                for (final (index, child) in widget.children.indexed)
                  _TabPage(
                    controller: widget.controller,
                    index: index,
                    child: child,
                  ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabPage extends StatefulWidget {
  const _TabPage({
    required this.controller,
    required this.index,
    required this.child,
  });

  final PageController controller;
  final int index;
  final Widget child;

  @override
  State<_TabPage> createState() => _TabPageState();
}

class _TabPageState extends State<_TabPage> with AutomaticKeepAliveClientMixin {
  late bool _shown = _shownNow ?? widget.controller.initialPage == widget.index;

  /// 去過的分頁。
  late bool _visited = _shown;

  // 畫面大小一時是零時，留著的範圍也是零，靠這個不被拆掉。
  @override
  bool get wantKeepAlive => _visited;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onMoved);
  }

  @override
  void didUpdateWidget(_TabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller == oldWidget.controller) return;
    oldWidget.controller.removeListener(_onMoved);
    widget.controller.addListener(_onMoved);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onMoved);
    super.dispose();
  }

  /// 露出一點就算；還沒排版、量不到位置時是 null。
  bool? get _shownNow {
    final controller = widget.controller;
    if (!controller.hasClients || !controller.position.hasContentDimensions) {
      return null;
    }
    return (controller.page! - widget.index).abs() < 1;
  }

  void _onMoved() {
    final shown = _shownNow ?? _shown;
    if (shown == _shown) return;
    setState(() {
      _shown = shown;
      _visited |= shown;
    });
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_visited) return const SizedBox.expand();
    return TickerMode(
      enabled: _shown,
      child: ExcludeSemantics(excluding: !_shown, child: widget.child),
    );
  }
}
