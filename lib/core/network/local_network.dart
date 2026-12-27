import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/utils/network_utils.dart';
import 'package:night_reader/core/utils/public_suffix.dart';

/// 書源的請求能連到哪裡（ADR 0089）。書源網址本身就在本機或區域網路的
/// （自己架在 NAS 上的書庫）照常連得到區域網路；其他書源連本機、區域網路
/// 與保留網段的請求一律擋下，不能拿來探測使用者家裡的路由器、NAS。
///
/// AI 試跑還沒套用的書源時另外帶著試跑的邊界（[trial]，ADR 0054）：登入
/// 資料只送往原本就用到的網站。
///
/// 跟著請求走：同一個 isolate 裡靠 Zone（[run]、[current]），送進 dio 的請求
/// 放在 `extra`（[extraKey]，轉址與 Cloudflare 重送照樣帶著），跨 isolate 的
/// 工作與背景網頁明確帶著這個物件。以後的書源請求規則加在這裡。
final class SourceNetPolicy {
  const SourceNetPolicy._({
    required this.allowLocalNetwork,
    this.trial,
    this.pinned = false,
  });

  /// 只連外面的網站：一般書源，以及不知道是哪個書源的請求。
  static const SourceNetPolicy publicOnly = SourceNetPolicy._(
    allowLocalNetwork: false,
  );

  /// 固定只連外面的網站：貼上的網址找書時，即使對上的是書源網址在區域
  /// 網路的書源也不放寬，請求與每一次轉址都一樣。其他書源工作照舊看書源
  /// 網址（[forSourceUrl]）。
  static const SourceNetPolicy publicOnlyPinned = SourceNetPolicy._(
    allowLocalNetwork: false,
    pinned: true,
  );

  /// 哪裡都能連：書源網址在區域網路的書源，以及使用者自己操作、不是書源
  /// 發出的請求（從網址匯入書源、匯入書架檔）。
  static const SourceNetPolicy anyNetwork = SourceNetPolicy._(
    allowLocalNetwork: true,
  );

  /// AI 試跑書源網址是 [sourceUrl] 的書源（修之前的那份）：能不能連區域網路
  /// 照它，登入資料只送往 [trial] 的網站。
  factory SourceNetPolicy.forTrial(String sourceUrl, SourceTrial trial) =>
      SourceNetPolicy._(
        allowLocalNetwork: isLocalNetworkSourceUrl(sourceUrl),
        trial: trial,
      );

  /// 能不能連到本機與區域網路。
  final bool allowLocalNetwork;

  /// AI 試跑的邊界；不是試跑是 null，請求照一般書源。
  final SourceTrial? trial;

  /// 這條路固定用目前這份規則，不照書源網址重算（[publicOnlyPinned]）。
  final bool pinned;

  /// 書源網址（[BaseSource.getKey]）是 [sourceUrl] 的書源；沒有書源（null）
  /// 時只連外面的網站。在 AI 試跑裡（[current] 帶著 [trial]）一律照試跑的：
  /// 試跑的書源網址是 AI 改過的，能不能連區域網路照修之前的。外面固定了
  /// 規則（[pinned]）時照固定的，不因為書源網址在區域網路而放寬。
  static SourceNetPolicy forSourceUrl(String? sourceUrl) {
    if (current case final policy? when policy.pinned) return policy;
    if (current case final policy? when policy.trial != null) return policy;
    return sourceUrl != null && isLocalNetworkSourceUrl(sourceUrl)
        ? anyNetwork
        : publicOnly;
  }

  static final Object _zoneKey = Object();

  /// 這段程式在哪個書源的請求規則裡跑；不在任何書源裡是 null。
  static SourceNetPolicy? get current =>
      Zone.current[_zoneKey] as SourceNetPolicy?;

  /// 在 [policy] 裡跑 [body]：裡面發的請求、開的背景網頁照它擋。
  static R run<R>(SourceNetPolicy policy, R Function() body) =>
      runZoned(body, zoneValues: {_zoneKey: policy});

  /// 請求選項 `extra` 裡放這個物件的鍵。
  static const String extraKey = 'sourceNetPolicy';

  /// 放進請求選項 `extra` 的一筆。
  Map<String, Object> toExtra() => {extraKey: this};

  /// 請求 [options] 的規則：自己帶著的，沒有時是發請求時所在的書源
  /// （[current]），都沒有時只連外面的網站。
  static SourceNetPolicy of(RequestOptions options) =>
      options.extra[extraKey] as SourceNetPolicy? ?? current ?? publicOnly;

  /// 把發請求時所在的書源（[current]）記進 [options]，之後轉址、重送都照它。
  static void stamp(RequestOptions options) {
    if (options.extra.containsKey(extraKey)) return;
    if (current case final policy?) options.extra[extraKey] = policy;
  }

  /// 送往 [url] 的請求能不能帶登入資料（登入標頭、書源與網站存的 Cookie）：
  /// 不是試跑都能；試跑時只有原本就用到的網站能（[SourceTrial.sites]）。
  bool sendsCredentialsTo(String url) => trial?.sites.allowsUrl(url) ?? true;

  /// 試跑時規則讀過登入資料（[SourceTrial.credentialsRead]）之後，同一次
  /// 規則執行不能再連原本沒用到的網站：讀出來的值可能夾在網址或標頭裡送走。
  /// [url] 是那樣的網站時丟出 [CredentialLeakBlockedException]。
  void checkCredentialLeak(String url) {
    final trial = this.trial;
    if (trial == null || !trial.credentialsRead) return;
    if (trial.sites.allowsUrl(url)) return;
    throw CredentialLeakBlockedException(CredentialSites.hostOf(url) ?? url);
  }

  /// [url] 這個網址這個書源連不連得到：不准連區域網路時查它的主機的位址，
  /// 落在本機或區域網路就丟出 [LocalNetworkBlockedException]。給交給系統
  /// 元件自己連的網址用（背景網頁、有聲書的播放器）；夜讀自己的連線在連線
  /// 那一層擋（[guardedConnection]）。不是網址的不管。
  Future<void> checkUrl(String url) async {
    if (allowLocalNetwork) return;
    // 中文網域先換成 punycode：`Uri` 把它百分比編碼，查不到位址。
    final host =
        Uri.tryParse(NetworkUtils.toRequestUrl(url.trim()))?.host ?? '';
    if (host.isEmpty) return;
    await publicAddressesOf(host);
  }

  @override
  bool operator ==(Object other) =>
      other is SourceNetPolicy &&
      other.allowLocalNetwork == allowLocalNetwork &&
      other.pinned == pinned &&
      other.trial == trial;

  @override
  int get hashCode => Object.hash(allowLocalNetwork, pinned, trial);

  @override
  String toString() =>
      'SourceNetPolicy(allowLocalNetwork: $allowLocalNetwork'
      '${pinned ? ', pinned' : ''}'
      '${trial == null ? '' : ', trial: $trial'})';
}

/// AI 試跑還沒套用的書源的邊界（ADR 0054）：AI 修復、修復異常書源與 AI
/// 建立書源拿候選書源試抓、解析、跑程式與校驗的時候。
///
/// - 登入資料（登入標頭、書源與網站存的 Cookie）只送往 [sites]，轉址到別的
///   網站時拿掉；網站回的 Cookie 也只存這些網站的。
/// - 規則 JS 改、清 Cookie 只動得到 [sites] 的。
/// - 規則讀過登入資料（[markCredentialsRead]）之後，這一次的工作不能再連
///   [sites] 以外的網站。
/// - 請求的代理一律用修之前的書源標頭寫的 [proxy]，AI 加的不用。
///
/// 跟著 [SourceNetPolicy] 跨 isolate 走：送出時複製當下的樣子，所以「讀過」
/// 只在同一次工作（一次校驗、一次試抓、一次跑程式）裡有效。
final class SourceTrial {
  SourceTrial({required this.sites, this.proxy});

  /// 原本就用到的網站：修之前的書源的功能性欄位寫到的網站，建立書源是貼上
  /// 的網址。
  final CredentialSites sites;

  /// 修之前的書源標頭寫的代理；沒有（或標頭是程式）是 null。
  final String? proxy;

  /// 這一次的工作裡，規則 JS 讀過非空的登入資料（登入資訊、登入標頭、書源
  /// 變數、規則存的變數、含登入標頭的書源標頭、網站的 Cookie）。
  bool get credentialsRead => _credentialsRead;
  bool _credentialsRead = false;

  /// 規則 JS 讀到了登入資料。
  void markCredentialsRead() => _credentialsRead = true;

  @override
  bool operator ==(Object other) =>
      other is SourceTrial && other.sites == sites && other.proxy == proxy;

  @override
  int get hashCode => Object.hash(sites, proxy);

  @override
  String toString() => 'SourceTrial($sites)';
}

/// 一組網站（[SourceTrial.sites]）：有可註冊網域的照可註冊網域比
/// （`www.a.com` 涵蓋 `m.a.com`，`foo.github.io` 不涵蓋 `bar.github.io`），
/// IP 與沒有可註冊網域的（`localhost`、單段的主機名）照整個主機名比。
final class CredentialSites {
  CredentialSites._(this.domains, this.hosts);

  /// [urls]（網址，或只有主機）的網站；讀不出主機的略過。
  factory CredentialSites.of(Iterable<String> urls) {
    final domains = <String>{};
    final hosts = <String>{};
    for (final url in urls) {
      final host = hostOf(url);
      if (host == null) continue;
      hosts.add(host);
      if (_domainOf(host) case final domain?) domains.add(domain);
    }
    return CredentialSites._(domains, hosts);
  }

  /// 照可註冊網域比的網站。
  final Set<String> domains;

  /// 寫到的每個主機（正規化過）；IP 與沒有可註冊網域的照這份比。
  final Set<String> hosts;

  /// [url]（網址，或只有主機）的網站在這一組裡。讀不出主機的不算。
  bool allowsUrl(String url) {
    final host = hostOf(url);
    if (host == null) return false;
    return switch (_domainOf(host)) {
      final domain? => domains.contains(domain),
      null => hosts.contains(host),
    };
  }

  /// [url] 的主機，正規化成比對用的樣子：小寫、中文網域換成 punycode、
  /// IPv6 去掉中括號並寫成標準寫法、去掉結尾的 `.`。沒有協定的當成
  /// `http://`（`//a.com/x`、`a.com`）；讀不出主機是 null。
  static String? hostOf(String url) {
    var text = url.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('//')) {
      text = 'http:$text';
    } else if (!text.contains('://')) {
      text = 'http://$text';
    }
    final Uri? uri;
    try {
      uri = Uri.tryParse(NetworkUtils.toRequestUrl(text));
    } on Object {
      return null;
    }
    var host = (uri?.host ?? '').toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.isEmpty) return null;
    if (InternetAddress.tryParse(host) case final address?) {
      return InternetAddress.fromRawAddress(address.rawAddress).address;
    }
    return host;
  }

  /// 照可註冊網域比的那段；IP 與沒有可註冊網域的是 null。
  static String? _domainOf(String host) {
    if (InternetAddress.tryParse(host) != null) return null;
    return registrableDomain(host);
  }

  @override
  bool operator ==(Object other) =>
      other is CredentialSites &&
      _sameSet(other.domains, domains) &&
      _sameSet(other.hosts, hosts);

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  @override
  int get hashCode => Object.hashAllUnordered([...domains, ...hosts]);

  @override
  String toString() => 'CredentialSites(${{...domains, ...hosts}.join(', ')})';
}

/// AI 試跑時規則讀過登入資料，接著要連原本沒用到的網站，被擋下來：寫給
/// AI 看得懂，請求不重試。
class CredentialLeakBlockedException extends AppException {
  CredentialLeakBlockedException(String host)
    : super('試跑時讀過登入資料後不能連到 $host（不是這個書源原本用到的網站）');
}

/// 書源想連本機或區域網路的位址，被擋下來：讀者看得出原因，請求不重試。
class LocalNetworkBlockedException extends AppException {
  LocalNetworkBlockedException(String host) : super('這個書源不能連到區域網路（$host）');
}

/// 書源網址 [sourceUrl] 本身就在本機或區域網路：只看網址寫的主機，不查
/// DNS（查了就能用一個指到家裡位址的網域把書源洗成區域網路的）。本機、
/// 區域網路與保留網段的 IP（[isLocalNetworkAddress]）、`localhost`、沒有點
/// 的單段主機名（`my-nas`），以及區域網路用的 `.local`、`.lan`、
/// `.home.arpa`、`.internal` 結尾。
bool isLocalNetworkSourceUrl(String sourceUrl) {
  var text = sourceUrl.trim();
  if (text.isEmpty) return false;
  if (!text.contains('://')) text = 'http://$text';
  final Uri uri;
  try {
    uri = Uri.parse(text);
  } on FormatException {
    return false;
  }
  var host = uri.host.toLowerCase();
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return false;
  if (_parseIpLiteral(host) case final address?) {
    return isLocalNetworkAddress(address);
  }
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  if (!host.contains('.')) return true;
  return _localSuffixes.any(host.endsWith);
}

/// [uri] 指到手機自己的 loopback：`localhost`、`127.0.0.0/8`、`::1`，以及
/// 系統接受的各種 IPv4 寫法。Android 17 起的區域網路權限只管連到其他裝置，
/// loopback 不問。
bool isLoopbackUri(Uri uri) {
  var host = uri.host.toLowerCase();
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return false;
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  final address = _parseIpLiteral(host);
  return address != null && _isLoopbackAddress(address);
}

bool _isLoopbackAddress(InternetAddress address) {
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return raw.isNotEmpty && raw[0] == 127;
  }
  if (address.type != InternetAddressType.IPv6 || raw.length != 16) {
    return false;
  }
  bool zeros(int from, int to) {
    for (var i = from; i < to; i++) {
      if (raw[i] != 0) return false;
    }
    return true;
  }

  if (zeros(0, 15) && raw[15] == 1) return true;
  final mapped =
      (raw[10] == 0xff && raw[11] == 0xff) || (raw[10] == 0 && raw[11] == 0);
  return zeros(0, 10) && mapped && raw[12] == 127;
}

/// [host] 的 IP 字面值；不是 IP 字面值時 null。
///
/// 作業系統與瀏覽器的解析器接受比點分十進位更多的 IPv4 寫法：1 到 4 段、
/// 每段十進位或 `0` 開頭八進位或 `0x` 開頭十六進位，最後一段可以是一個
/// 32 位數（`127.1`、`0177.0.0.1`、`2130706433`、`0x7f.0.0.1`）。只比對
/// 點分十進位時，這些寫法會漏掉本機與區域網路。結尾的點與外面包住的
/// `[]`（IPv6）也照系統的寫法收。
InternetAddress? _parseIpLiteral(String host) {
  var text = host.trim();
  if (text.startsWith('[') && text.endsWith(']')) {
    text = text.substring(1, text.length - 1);
  }
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  if (text.isEmpty) return null;
  final direct = InternetAddress.tryParse(text);
  if (direct != null) return direct;
  final raw = _parseIpv4Literal(text);
  return raw == null ? null : InternetAddress.fromRawAddress(raw);
}

Uint8List? _parseIpv4Literal(String text) {
  final parts = text.split('.');
  if (parts.isEmpty || parts.length > 4) return null;
  var value = 0;
  for (var i = 0; i < parts.length; i++) {
    final part = _parseIpv4Part(parts[i]);
    if (part == null) return null;
    final bytes = i == parts.length - 1 ? 4 - i : 1;
    if (part >= 1 << (8 * bytes)) return null;
    value = (value << (8 * bytes)) | part;
  }
  return Uint8List.fromList([
    (value >> 24) & 0xff,
    (value >> 16) & 0xff,
    (value >> 8) & 0xff,
    value & 0xff,
  ]);
}

/// 一段 IPv4 數字：十進位、`0` 開頭是八進位、`0x` 開頭是十六進位，同
/// `inet_aton`。不是這幾種寫法時 null。
int? _parseIpv4Part(String part) {
  if (part.isEmpty) return null;
  var radix = 10;
  var digits = part;
  if (part.length > 2 && part[0] == '0' && (part[1] == 'x' || part[1] == 'X')) {
    radix = 16;
    digits = part.substring(2);
  } else if (part.length > 1 && part[0] == '0') {
    radix = 8;
    digits = part.substring(1);
  }
  if (digits.isEmpty) return null;
  for (final code in digits.codeUnits) {
    final digit = switch (radix) {
      8 => code >= 0x30 && code <= 0x37,
      16 =>
        (code >= 0x30 && code <= 0x39) ||
            (code >= 0x41 && code <= 0x46) ||
            (code >= 0x61 && code <= 0x66),
      _ => code >= 0x30 && code <= 0x39,
    };
    if (!digit) return null;
  }
  return int.tryParse(digits, radix: radix);
}

const List<String> _localSuffixes = [
  '.local',
  '.lan',
  '.home.arpa',
  '.internal',
];

/// [address] 是本機、區域網路或不該從手機連出去的保留位址：
///
/// - IPv4：`0.0.0.0/8`、`10/8`、`100.64/10`（電信業者 NAT、Tailscale）、
///   `127/8`、`169.254/16`、`172.16/12`、`192.168/16`、`224/4`（群播）與
///   `240/4`（保留、廣播）。
/// - IPv6：`::`、`::1`、`fc00::/7`、`fe80::/10`、`fec0::/10`、`ff00::/8`；
///   裡面藏著 IPv4 的（`::ffff:0:0/96`、`::/96`、NAT64 `64:ff9b::/96`、
///   6to4 `2002::/16`）照那個 IPv4 判斷，`64:ff9b:1::/48`（區域 NAT64）
///   一律算。
bool isLocalNetworkAddress(InternetAddress address) {
  final raw = address.rawAddress;
  switch (address.type) {
    case InternetAddressType.IPv4:
      return _isLocalIPv4(raw);
    case InternetAddressType.IPv6:
      return _isLocalIPv6(raw);
    default:
      return true;
  }
}

bool _isLocalIPv4(List<int> raw) {
  final a = raw[0];
  final b = raw[1];
  return a == 0 ||
      a == 10 ||
      a == 127 ||
      (a == 100 && b >= 64 && b <= 127) ||
      (a == 169 && b == 254) ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      a >= 224;
}

bool _isLocalIPv6(List<int> raw) {
  bool zeros(int from, int to) {
    for (var i = from; i < to; i++) {
      if (raw[i] != 0) return false;
    }
    return true;
  }

  // ::ffff:a.b.c.d 與 ::a.b.c.d（含 :: 與 ::1，落在 0.0.0.0/8）。
  if (zeros(0, 10) &&
      ((raw[10] == 0xff && raw[11] == 0xff) ||
          (raw[10] == 0 && raw[11] == 0))) {
    return _isLocalIPv4(raw.sublist(12));
  }
  // NAT64：64:ff9b::/96 照藏著的 IPv4；64:ff9b:1::/48 是區域網路自己的。
  if (raw[0] == 0x00 && raw[1] == 0x64 && raw[2] == 0xff && raw[3] == 0x9b) {
    if (zeros(4, 12)) return _isLocalIPv4(raw.sublist(12));
    if (raw[4] == 0 && raw[5] == 1) return true;
  }
  // 6to4：2002:aabb:ccdd::/48 照 a.b.c.d。
  if (raw[0] == 0x20 && raw[1] == 0x02) return _isLocalIPv4(raw.sublist(2, 6));
  final first = raw[0];
  return (first & 0xfe) == 0xfc || // fc00::/7
      (first == 0xfe && (raw[1] & 0x80) == 0x80) || // fe80::/10、fec0::/10
      first == 0xff; // 群播
}

/// 查 [host] 的位址；測試換成假的 DNS，查到的位址照樣經過
/// [isLocalNetworkAddress] 檢查。
@visibleForTesting
Future<List<InternetAddress>> Function(String host) lookupHost =
    InternetAddress.lookup;

/// [host] 的位址，只要有一筆落在本機或區域網路就丟出
/// [LocalNetworkBlockedException]：DNS 同時給一個外面的、一個家裡的位址時，
/// 連線可能落到家裡那個。
Future<List<InternetAddress>> publicAddressesOf(String host) async {
  final bare = host.startsWith('[') && host.endsWith(']')
      ? host.substring(1, host.length - 1)
      : host;
  final literal = _parseIpLiteral(bare);
  final addresses = literal != null ? [literal] : await lookupHost(bare);
  if (addresses.isEmpty) {
    throw SocketException('Failed host lookup: \'$bare\'');
  }
  if (addresses.any(isLocalNetworkAddress)) {
    throw LocalNetworkBlockedException(bare);
  }
  return addresses;
}

/// 經代理連的網站 [host]：本機查得到位址、而且落在本機或區域網路時丟出
/// [LocalNetworkBlockedException]。查不到的照樣交給代理（SOCKS 代理常替
/// 手機查網域），連線是從代理那頭出去，到不了使用者家裡的網路。
Future<void> checkHostBehindProxy(String host) async {
  try {
    await publicAddressesOf(host);
  } on SocketException {
    // 本機查不到：交給代理。
  }
}

/// 不准連區域網路的書源連線（`HttpClient.connectionFactory`）：主機只查一次
/// DNS，每個位址都檢查過，再直接連查到的位址（不讓系統連的時候再查一次，
/// 換成家裡的位址）；https 用原本的主機名做 TLS（SNI），憑證照書源的連線
/// 不驗（ADR 0063）。轉址的每一跳都是一條新連線，一樣經過這裡。經系統的
/// HTTP 代理時代理與網站兩邊都檢查，交給 HttpClient 開通道。
Future<ConnectionTask<Socket>> guardedConnection(
  Uri uri,
  String? proxyHost,
  int? proxyPort,
) async {
  Future<List<InternetAddress>> checked() async {
    final addresses = await publicAddressesOf(proxyHost ?? uri.host);
    if (proxyHost != null) await checkHostBehindProxy(uri.host);
    return addresses;
  }

  return connectToAddresses(
    uri,
    checked(),
    port:
        proxyPort ??
        (uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80)),
    viaProxy: proxyHost != null,
  );
}

/// 連到 [addresses]（[guardedConnection] 檢查過的位址）的 [port]
/// （[connectToAny]）；[uri] 是 https、又不是經代理（[viaProxy]）時用它的
/// 主機名做 TLS。傳回的連線取消時（HttpClient 逾時、不要了），查位址、連線、
/// TLS 哪一步都停下，連上的關掉。
@visibleForTesting
ConnectionTask<Socket> connectToAddresses(
  Uri uri,
  Future<List<InternetAddress>> addresses, {
  required int port,
  bool viaProxy = false,
}) {
  var cancelled = false;
  ConnectionTask<Socket>? pending;
  Socket? open;
  void checkCancelled() {
    if (cancelled) throw const SocketException('連線已取消');
  }

  Future<Socket> connect() async {
    final candidates = await addresses;
    checkCancelled();
    final task = pending = connectToAny(candidates, port);
    final socket = open = await task.socket;
    checkCancelled();
    if (uri.scheme != 'https' || viaProxy) return socket;
    final secure = open = await SecureSocket.secure(
      socket,
      host: uri.host,
      onBadCertificate: (_) => true,
    );
    checkCancelled();
    return secure;
  }

  Future<Socket> connectOrClose() async {
    try {
      return await connect();
    } catch (_) {
      open?.destroy();
      rethrow;
    }
  }

  // 擋下的位址不用真的等就失敗，HttpClient 還沒來得及接；先標成有人處理，
  // 錯誤照樣交給之後接上的 HttpClient，不會變成沒人接的錯誤。
  final socket = connectOrClose()..ignore();
  return ConnectionTask.fromSocket(socket, () {
    cancelled = true;
    pending?.cancel();
    open?.destroy();
  });
}

/// 前一個位址等多久還沒連上，就同時試下一個（同系統的 `Socket.connect`）。
const Duration _nextAddressAfter = Duration(milliseconds: 250);

/// 連到 [addresses] 其中一個的 [port]，不再查 DNS：照順序開始連，前一個
/// 連不上或 [_nextAddressAfter] 還沒連上就同時試下一個，用最先連上的、其他
/// 的取消，和系統自己連一個網域時一樣（IPv6 不通的網路不會卡在第一個
/// 位址等到逾時）。全部連不上時丟出最後一個錯誤。
ConnectionTask<Socket> connectToAny(List<InternetAddress> addresses, int port) {
  if (addresses.isEmpty) {
    return ConnectionTask.fromSocket(
      Future.error(const SocketException('沒有位址可以連')),
      () {},
    );
  }
  final done = Completer<Socket>();
  final attempts = <ConnectionTask<Socket>>[];
  Timer? timer;
  var started = 0;
  var failed = 0;

  void stopAll() {
    timer?.cancel();
    for (final attempt in attempts) {
      attempt.cancel();
    }
    attempts.clear();
  }

  late final void Function() startNext;
  void fail(Object error) {
    if (done.isCompleted) return;
    if (++failed == addresses.length) {
      timer?.cancel();
      done.completeError(error);
    } else {
      startNext();
    }
  }

  startNext = () {
    timer?.cancel();
    if (done.isCompleted || started >= addresses.length) return;
    final address = addresses[started++];
    timer = Timer(_nextAddressAfter, startNext);
    Socket.startConnect(address, port).then<void>((attempt) {
      if (done.isCompleted) {
        attempt.cancel();
        return;
      }
      attempts.add(attempt);
      attempt.socket.then<void>((socket) {
        if (done.isCompleted) {
          socket.destroy();
          return;
        }
        attempts.remove(attempt);
        stopAll();
        done.complete(socket);
      }, onError: fail);
    }, onError: fail);
  };

  startNext();
  final socket = done.future..ignore();
  return ConnectionTask.fromSocket(socket, () {
    stopAll();
    if (!done.isCompleted) {
      done.completeError(const SocketException('連線已取消'));
    }
  });
}
