import 'dart:async';

import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/network/local_network.dart';

/// 網站的回應是不是被擋下來的頁面。
enum BlockedPage {
  /// 正常內容。
  none,

  /// Cloudflare 的瀏覽器檢查（「請稍候」「Just a moment」）：真的瀏覽器
  /// 開著等一下多半會自己通過。
  challenge,

  /// 網站直接封鎖這個網路（IP 或地區），換網路以前誰來開都一樣。
  blocked,
}

/// 依狀態碼、標頭與內容判斷 [BlockedPage]。只看 403、429、503：被擋的頁面
/// 都用這幾個狀態碼，正常頁面裡提到 Cloudflare 的字不算。
BlockedPage classifyBlockedPage({
  required int? statusCode,
  required Map<String, List<String>> headers,
  required String body,
}) {
  if (statusCode != 403 && statusCode != 429 && statusCode != 503) {
    return BlockedPage.none;
  }
  String? header(String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value.join(',');
    }
    return null;
  }

  // Cloudflare 在檢查頁加上這個標頭；舊的頁面沒有，再看內容。
  if (header('cf-mitigated')?.toLowerCase().contains('challenge') ?? false) {
    return BlockedPage.challenge;
  }
  if (_challengeMarkers.any(body.contains)) return BlockedPage.challenge;
  final fromCloudflare =
      header('cf-ray') != null ||
      (header('server')?.toLowerCase().contains('cloudflare') ?? false);
  if (fromCloudflare && _cloudflareBlockMarkers.any(body.contains)) {
    return BlockedPage.blocked;
  }
  if (_firewallBlockMarkers.any(body.contains)) return BlockedPage.blocked;
  return BlockedPage.none;
}

/// Cloudflare 檢查頁才有的程式與網址。
const List<String> _challengeMarkers = [
  'window._cf_chl_opt',
  '/cdn-cgi/challenge-platform/',
];

/// Cloudflare 的封鎖頁（「Sorry, you have been blocked」）。
const List<String> _cloudflareBlockMarkers = [
  'Sorry, you have been blocked',
  'cf-error-details',
];

/// 網站自己的防火牆寫明依 IP 或地區擋下。
const List<String> _firewallBlockMarkers = ['IP归属地不受信任', 'IP歸屬地不受信任'];

/// 通過 Cloudflare 檢查的結果，可以跨 isolate 傳。
final class ClearanceResult {
  const ClearanceResult._(this.outcome, {this.cookies = '', this.userAgent});

  const ClearanceResult.passed({
    required String cookies,
    required String? userAgent,
  }) : this._(ClearanceOutcome.passed, cookies: cookies, userAgent: userAgent);

  const ClearanceResult.needsHuman()
    : this._(ClearanceOutcome.needsHuman, userAgent: null);

  const ClearanceResult.failed() : this._(ClearanceOutcome.failed);

  const ClearanceResult.rejected() : this._(ClearanceOutcome.rejected);

  final ClearanceOutcome outcome;

  /// 瀏覽器拿到的這個網站的 Cookie（`a=1; b=2`），含網頁程式讀不到的
  /// `cf_clearance`。
  final String cookies;

  /// 通過檢查的瀏覽器標識；Cloudflare 的通行 Cookie 只對同一個標識有效。
  final String? userAgent;
}

enum ClearanceOutcome {
  passed,

  /// 等到最後還是停在要真人勾選的那一步。
  needsHuman,

  /// 沒有 WebView、載不到，或時間到了還沒通過。
  failed,

  /// 瀏覽器不久前通過了，網站還是擋下夜讀帶著通行 Cookie 的請求
  /// （[CloudflareClearance.markRejected]）。
  rejected,
}

/// 用真的瀏覽器通過 Cloudflare 檢查，只在主 isolate 做。[policy] 是發出
/// 請求的書源能不能連區域網路，瀏覽器的跳轉照它擋（ADR 0089）；用
/// [userAgent] 這個標識開網站，null 是手機瀏覽器自己的。
abstract interface class CloudflareSolver {
  Future<ClearanceResult> solve(
    Uri uri,
    SourceNetPolicy policy,
    String? userAgent,
  );
}

/// 一次檢查：網站、書源能不能連區域網路、用哪個標識開瀏覽器（手機瀏覽器自己的
/// 是 null）。
typedef _Check = (String host, SourceNetPolicy policy, String? userAgent);

/// 請瀏覽器通過 [uri] 所在網站的 Cloudflare 檢查。同一個網站同時只做一
/// 次，一起等的請求共用結果；通不過的網站記下來，一段時間內直接回報，不
/// 讓每一個請求都再開一次瀏覽器等上半分鐘。
///
/// 通行 Cookie 只對通過檢查的標識有效。書源寫了手機瀏覽器標識的先用它；其他的
/// （沒寫、寫電腦版或程式庫名稱、寫的通不過）用手機瀏覽器自己的，網站接受了就
/// 一直送它（[markAccepted]）。電腦版標識不拿來試：瀏覽器的其他特徵仍是手機，
/// 網站的檢查不放行（2026-12-30 在模擬器上實測），白等半分鐘，搜尋早就逾時。
abstract final class CloudflareClearance {
  /// 主 isolate 的瀏覽器（App 啟動時設定）；測試換成假的。
  static CloudflareSolver? solver;

  /// worker isolate 設定：交給主 isolate 做，閱讀與各個校驗共用同一份
  /// 紀錄。
  static Future<ClearanceResult> Function(
    Uri uri,
    SourceNetPolicy policy,
    String? userAgent,
  )?
  delegate;
  static Future<void> Function(
    Uri uri,
    SourceNetPolicy policy,
    String? userAgent,
  )?
  rejectedDelegate;

  /// 通不過的網站多久之內不再試。一次檢查最多要等半分鐘，閱讀、下載與搜尋
  /// 會對同一個網站連發好幾十個請求；十分鐘內網站的判定通常不會變，過了
  /// 再給它一次機會。
  static const Duration failureMemory = Duration(minutes: 10);

  static Future<void> Function(Uri uri, String? userAgent)? acceptedDelegate;

  static final Map<_Check, Future<ClearanceResult>> _inFlight = {};
  static final Map<_Check, (DateTime, ClearanceResult)> _recentFailures = {};

  /// 書源寫的手機瀏覽器標識通不過的時間：[failureMemory] 內直接用手機瀏覽器
  /// 自己的。兩種都試過要一分鐘，搜尋與校驗等不到那時就取消了；不記的話，下次
  /// 又從通不過的試起，一直等不到結果。
  static final Map<_Check, DateTime> _writtenFailures = {};

  static final RegExp _mobileBrowser = RegExp(
    r'^mozilla/.*\b(android|iphone|ipad|ipod|mobile)\b',
    caseSensitive: false,
  );

  /// 書源寫的標識是 [written]（沒寫是 null）時，現在會做的是哪一次檢查。
  static _Check _checkFor(
    String host,
    SourceNetPolicy policy,
    String? written,
  ) {
    final shared = (host, policy, null);
    if (written == null ||
        !_mobileBrowser.hasMatch(written) ||
        WebViewUserAgent.usedFor(host, written)) {
      return shared;
    }
    final own = (host, policy, written);
    final failedAt = _writtenFailures[own];
    final failed =
        failedAt != null && DateTime.now().difference(failedAt) < failureMemory;
    return failed ? shared : own;
  }

  /// [policy] 是發出請求的書源的（[SourceNetPolicy]），[userAgent] 是書源寫的
  /// 標識，沒寫是 null；同一個網站准與不准連區域網路、開瀏覽器用的標識不同的
  /// 請求各開各的瀏覽器，不共用結果。
  static Future<ClearanceResult> clear(
    Uri uri, {
    SourceNetPolicy policy = SourceNetPolicy.publicOnly,
    String? userAgent,
  }) {
    final delegate = CloudflareClearance.delegate;
    if (delegate != null) return delegate(uri, policy, userAgent);
    final solver = CloudflareClearance.solver;
    if (solver == null) return Future.value(const ClearanceResult.failed());
    final key = _checkFor(uri.host, policy, userAgent);
    final failure = _recentFailures[key];
    if (failure != null) {
      if (DateTime.now().difference(failure.$1) < failureMemory) {
        return Future.value(failure.$2);
      }
      _recentFailures.remove(key);
    }
    return _inFlight[key] ??= _solve(solver, uri, key);
  }

  static Future<ClearanceResult> _solve(
    CloudflareSolver solver,
    Uri uri,
    _Check key,
  ) async {
    final (_, policy, userAgent) = key;
    ClearanceResult result;
    try {
      result = await solver.solve(uri, policy, userAgent);
    } catch (_) {
      result = const ClearanceResult.failed();
    }
    // 移除的就是這一次自己，不能等它。
    _inFlight.remove(key)?.ignore();
    final passed = result.outcome == ClearanceOutcome.passed;
    if (userAgent == null) {
      if (passed) {
        WebViewUserAgent.value = result.userAgent;
      } else {
        _recentFailures[key] = (DateTime.now(), result);
      }
    } else if (!passed) {
      _writtenFailures[key] = DateTime.now();
      return clear(uri, policy: policy, userAgent: userAgent);
    }
    return result;
  }

  /// 瀏覽器通過了，帶著通行 Cookie 重送卻還是被擋（網站不接受夜讀的請求）：
  /// 和通不過一樣記下來。
  static Future<void> markRejected(
    Uri uri,
    SourceNetPolicy policy,
    String? userAgent,
  ) async {
    final delegate = rejectedDelegate;
    if (delegate != null) return delegate(uri, policy, userAgent);
    _recentFailures[_checkFor(uri.host, policy, userAgent)] = (
      DateTime.now(),
      const ClearanceResult.rejected(),
    );
  }

  /// 用手機瀏覽器自己的標識通過檢查，重送也沒再被擋：這個網站之後一直送它
  /// （[WebViewUserAgent.usedFor]）。瀏覽器通過了還不算：網站一時加嚴、照樣擋
  /// 下夜讀的話，記下來只會讓書源一直拿到手機版網頁。
  static Future<void> markAccepted(Uri uri, String? userAgent) async {
    if (WebViewUserAgent.usedFor(uri.host, userAgent)) return;
    final delegate = acceptedDelegate;
    if (delegate != null) return delegate(uri, userAgent);
    WebViewUserAgent.useFor(uri.host, userAgent);
  }

  /// 測試用：忘掉進行中與記下的結果。
  static void reset() {
    _inFlight.clear();
    _recentFailures.clear();
    _writtenFailures.clear();
  }
}

/// 手機內建瀏覽器的瀏覽器標識。用它通過 Cloudflare 檢查的網站之後都送它
/// （[usedFor]），規則的 `java.getWebViewUA()` 也傳回它。主 isolate 開 App
/// 時用上次存下的（[onStore]），夜讀自己打開瀏覽器時再讀一次新的，轉給
/// worker；從沒讀過時是 null。不為了讀它在開 App 時載入瀏覽器元件：第一次
/// 載入在主執行緒上要 70–95ms（2026-11-05 在手機上量到，正好卡住書架上的
/// 動畫）。
abstract final class WebViewUserAgent {
  static String? _value;

  /// 主 isolate 設定時轉給 worker（[onChanged]）。
  static void Function(String userAgent)? onChanged;

  /// 主 isolate 讀到新的標識時存起來，下次開 App 先用。
  static void Function(String userAgent)? onStore;

  static String? get value => _value;

  static set value(String? userAgent) {
    if (userAgent == null || userAgent.isEmpty || userAgent == _value) return;
    _value = userAgent;
    onChanged?.call(userAgent);
    onStore?.call(userAgent);
  }

  static final Set<String> _sites = {};

  /// 主 isolate 多記一個網站時轉給 worker。
  static void Function(String site)? onSiteAdded;

  /// 主 isolate 多記一個網站時整份存起來，下次開 App 還記得。
  static void Function(List<String> sites)? onStoreSites;

  /// 記著的網站，給 [restoreSites]（下次開 App、另一個 isolate）。
  static List<String> get sites => List.unmodifiable(_sites);

  static void restoreSites(Iterable<String> sites) => _sites.addAll(sites);

  /// 寫 [written] 這個標識（沒寫是 null）的書源，連 [host] 時是不是改送手機
  /// 瀏覽器的標識：用它通過過檢查，網站也接受了。有的網站只是偶爾檢查，不記
  /// 著的話，檢查前後會送不同的標識，網站一下回電腦版、一下回手機版網頁。
  static bool usedFor(String host, String? written) =>
      _sites.contains(_site(host, written));

  /// 見 [usedFor]；只在主 isolate 由 [CloudflareClearance.markAccepted] 呼叫。
  static void useFor(String host, String? written) {
    final site = _site(host, written);
    if (!_sites.add(site)) return;
    onSiteAdded?.call(site);
    onStoreSites?.call(sites);
  }

  static String _site(String host, String? written) =>
      written == null ? host : '$host $written';

  /// 測試用：忘掉記著的網站。
  static void resetSites() => _sites.clear();
}

/// 網站要求真人勾選才能通過 Cloudflare 檢查；夜讀不替你勾，這個網站當成
/// 不能用。
class HumanVerificationRequiredException extends AppException {
  HumanVerificationRequiredException() : super('網站要求真人驗證，夜讀不能自動通過');
}

/// 網站封鎖了目前的網路（IP 或地區）。
class SiteBlockedException extends AppException {
  SiteBlockedException() : super('網站封鎖了目前的網路，換一個網路才能用');
}

/// Cloudflare 檢查沒有自動通過（逾時或載不到）。
class ChallengeNotPassedException extends AppException {
  ChallengeNotPassedException() : super('網站的瀏覽器檢查沒有通過');
}
