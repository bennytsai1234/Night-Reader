import 'package:night_reader/core/network/local_network.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// 書源叫出的網頁（背景網頁、登入與網頁驗證的瀏覽器）只開網站的網址：
/// `file://`、`content://` 這類會讓網頁讀到 App 自己的檔案（設定、資料庫），
/// 網頁的內容再交回書源的程式（ADR 0088）。
bool isWebPageUrl(String url) {
  final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

/// Android 的 WebView 不准讀手機上的檔案與 `content://` 的資料：Android 10
/// 以前預設准。
Future<void> blockLocalFiles(WebViewController controller) async {
  final platform = controller.platform;
  if (platform is AndroidWebViewController) {
    await platform.setAllowFileAccess(false);
    await platform.setAllowContentAccess(false);
  }
}

/// 書源在背景開的網頁（背景網頁、Cloudflare 檢查）要不要開 [url]；開得了是
/// null，不開時是原因。一開始載入的網址、主頁框的跳轉與轉址都問這裡：
///
/// - 主頁框只開網站的網址（[isWebPageUrl]，ADR 0088），`about:` 除外；頁面
///   裡的框架（iOS 會回報）照網頁自己的規則。
/// - 不准連區域網路的書源（[policy]）連本機與區域網路的位址都不開，框架
///   也一樣（ADR 0089）。網頁裡的程式自己發的請求、圖片這類不經過這裡，
///   WebView 連線時也會再查一次 DNS，這兩個擋不到。
///
/// 使用者自己操作的登入瀏覽器不問這裡。
Future<Exception?> backgroundPageBlocked(
  String url, {
  required SourceNetPolicy policy,
  bool isMainFrame = true,
}) async {
  final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase();
  if (!isWebPageUrl(url)) {
    if (!isMainFrame || scheme == 'about') return null;
    return Exception('網頁只開 http、https 的網址：$url');
  }
  try {
    await policy.checkUrl(url);
  } on Exception catch (error) {
    // 查不到位址的也不開：WebView 自己再查時可能查到家裡的位址。
    return error;
  }
  return null;
}
