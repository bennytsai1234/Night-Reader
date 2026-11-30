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
