// 書架列表的樣子：「整理」選單的「列表併成一面」（ADR 0079），跟著多台手機同步。
// 書架順序（預設封面的天空顏色）也記在這裡。
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract final class ShelfLook {
  /// 書架列表併成一個面：書與書之間不留縫，只有第一本上緣、最後一本下緣是圓角。
  static final ValueNotifier<bool> mergedList = ValueNotifier<bool>(false);

  /// 開 App 時在第一幀前讀回來：書架骨架第一幀就照它排。書架順序同時清空，
  /// 測試之間不帶著上一個測試的書架。
  static void restore(SharedPreferences prefs) {
    readMergedList(prefs);
    setShelfOrder(const []);
  }

  /// 讀回「列表併成一面」；同步套用了另一台的設定時書架也照它重讀。
  static void readMergedList(SharedPreferences prefs) {
    mergedList.value = prefs.getBool(PreferKey.shelfMergedList) ?? false;
  }

  /// 書架現在的順序。
  static ShelfOrder get order => _order;
  static ShelfOrder _order = const ShelfOrder._({}, 0);

  /// 書架上的位置變了就通知，給書架以外的封面跟著換（書架自己的照
  /// [ShelfOrderScope]）。書架頁在 build 裡設定順序，聽的人只能重畫、不能重建。
  static Listenable get orderChanges => _orderChanges;
  static final ValueNotifier<int> _orderChanges = ValueNotifier<int>(0);

  static void setShelfOrder(List<String> shown) {
    final order = ShelfOrder._({
      for (var i = 0; i < shown.length; i++) shown[i]: i,
    }, shown.length);
    if (order._total == _order._total && mapEquals(order._at, _order._at)) {
      return;
    }
    _order = order;
    _orderChanges.value++;
  }

  /// 書換了書源、網址跟著換了（[BookSwitchedEvent]）：書架被蓋著時要露出來
  /// 才重讀，這之前新網址先沿用舊網址的位置，換源後重開的播放器封面才不會
  /// 變成中間的顏色。
  static void bookSwitched(BookSwitchedEvent event) {
    final index = _order._at[event.fromBookUrl];
    if (index == null) return;
    final at = Map.of(_order._at)..remove(event.fromBookUrl);
    at[event.toBookUrl] = index;
    _order = ShelfOrder._(at, _order._total);
  }

  /// 這本書在書架上的位置，見 [ShelfOrder.positionOf]。
  static double? positionOf(String? bookUrl) => _order.positionOf(bookUrl);
}

/// 書架某一刻由上到下的順序，鍵是書的網址（`Book.bookUrl`）：同名的書，不論
/// 作者、書源或類別，各自是一本、各有位置；預設封面照它排顏色。
@immutable
class ShelfOrder {
  const ShelfOrder._(this._at, this._total);

  final Map<String, int> _at;
  final int _total;

  /// 這本書的位置，0 是最上面、1 是最下面；不在書架上時是 null。
  double? positionOf(String? bookUrl) {
    final index = bookUrl == null ? null : _at[bookUrl];
    if (index == null) return null;
    return _total <= 1 ? 0 : index / (_total - 1);
  }
}

/// 書架的一份清單照哪個順序畫。換排序、換檢視時整頁交叉淡化，淡出中的那一份
/// 留著自己的 [order]，不跟著換成新順序的顏色。鍵是書的網址：只有位置真的變了
/// 的封面重建。
class ShelfOrderScope extends InheritedModel<String> {
  const ShelfOrderScope({super.key, required this.order, required super.child});

  final ShelfOrder order;

  /// [bookUrl] 這本書所在那份清單的順序；不在書架清單裡是 null。
  static ShelfOrder? maybeOf(BuildContext context, String? bookUrl) =>
      InheritedModel.inheritFrom<ShelfOrderScope>(
        context,
        aspect: bookUrl ?? '',
      )?.order;

  @override
  bool updateShouldNotify(ShelfOrderScope oldWidget) =>
      !identical(order, oldWidget.order);

  @override
  bool updateShouldNotifyDependent(
    ShelfOrderScope oldWidget,
    Set<String> dependencies,
  ) => dependencies.any(
    (url) => order.positionOf(url) != oldWidget.order.positionOf(url),
  );
}
