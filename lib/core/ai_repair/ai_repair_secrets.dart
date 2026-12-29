import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart' show DefaultCookieJar;

import '../models/source/base_source.dart';
import '../models/source/book_source.dart';
import '../network/cookie_store.dart';
import '../network/interceptors/lenient_cookie_manager.dart';
import '../network/network_service.dart';
import '../network/secret_text.dart';
import '../network/source_cookie_jar.dart';
import '../diagnostics/app_log_service.dart';
import '../utils/network_utils.dart';
import 'trial_boundary.dart';

/// 送給 AI 的內容裡換掉秘密的那段字。
const String aiRepairRedacted = hiddenSecret;

/// 這個書源的秘密（ADR 0054：登入資料、Cookie 與書源變數不送）：登入表單
/// 填的內容、登入標頭、夜讀存的網站 Cookie（規則寫的與網路層 Cookie 罐裡的；
/// 書源的網站，和規則裡明寫的其他網站）、書源變數，與書源標頭裡的 Cookie、
/// Authorization 與代理（帳號密碼）。它們抓網頁時照常帶上，值會出現
/// 在試抓的網址、除錯紀錄與錯誤訊息裡，送出前用 [redactAiRepairSecrets]
/// 換掉。讀不到的那一種略過：書源抓網頁時同樣讀不到。
Future<Set<String>> aiRepairSecretsOf(BookSource source) async {
  final secrets = <String>{};
  void addAll(Iterable<String> values) {
    for (final value in values) {
      final trimmed = value.trim();
      if (trimmed.length >= minSecretLength) secrets.add(trimmed);
    }
  }

  Future<void> read(String what, Future<void> Function() work) async {
    try {
      await work();
    } catch (error) {
      AppLog.e('AI 修書源讀不到書源的$what（${error.runtimeType}）');
    }
  }

  addAll(source.sensitiveHeaderValues);
  await read('登入資料', () async {
    final info = await source.getLoginInfo();
    addAll([?info, ...?(await source.getLoginInfoMap())?.values]);
  });
  await read('登入標頭', () async {
    final raw = await source.getLoginHeader();
    addAll([
      ?raw,
      for (final MapEntry(:key, :value) in BaseSource.decodeLoginHeader(
        raw,
      ).entries)
        ...headerSecretValues(key, value),
    ]);
  });
  // 搜尋、接口常放在另一個網域，那邊存的登入也會印在抓回來的內容裡。
  final uri = NetworkUtils.cookieJarUri(source.getKey());
  final written = credentialSitesOf(source);
  final sites = {
    if (uri != null) NetworkUtils.getSubDomain('$uri'),
    ...written.domains,
    for (final host in written.hosts)
      NetworkUtils.getSubDomain('${Uri(scheme: 'https', host: host)}'),
  };
  await read('Cookie', () async {
    final store = CookieStore();
    final saved = await Future.wait([
      store.getCookie(source.getKey()),
      for (final site in sites)
        store.getCookie('${Uri(scheme: 'https', host: site)}'),
    ]);
    addAll(saved.expand(cookieValuesOf));
  });
  // 網站回的 Cookie 存在網路層的 Cookie 罐，抓網頁時照網址帶上（同一個網站
  // 別的書源存的也算），值可能被網頁原樣印出來。只在某個路徑或子網域有效的，
  // 書源抓那一頁時照樣帶上，這次開 App 還沒連過的也是。
  await read('網站的 Cookie 罐', () async {
    final jar = NetworkService().cookieJar;
    try {
      if (jar is SourceCookieJar) await jar.loadSites(sites);
    } finally {
      // 有一個子網域讀不到時，讀得到的照樣遮。
      if (jar is DefaultCookieJar) {
        for (final site in sites) {
          addAll(siteCookieValues(jar, site));
        }
      }
    }
    if (uri == null) return;
    addAll((await jar.loadForRequest(uri)).map(cookieValueForRequest));
  });
  await read('書源變數', () async {
    final variable = await source.getVariable();
    addAll(savedSecretValues(variable));
  });
  return secrets;
}

/// [text] 裡出現的每個秘密換成 [aiRepairRedacted]（[hideSecrets]）。
String redactAiRepairSecrets(String text, Set<String> secrets) =>
    hideSecrets(text, secrets);

/// [text] 從 [start] 到 [end] 的那一段，遮掉 [secrets] 給 AI 看（讀頁、讀
/// 章節分段）。切點落在一段秘密中間時往外延到整段，前後兩段都只看得到遮過
/// 的；位置照原文算，秘密清單在兩次讀之間變了，接著讀也不缺字、不重複。
({String text, int start, int end}) aiRepairSlice(
  String text,
  int start,
  int end,
  Set<String> secrets,
) {
  final forms = {for (final secret in secrets) ...secretForms(secret)};
  final from = secretBoundary(text, start, forms, toEnd: false);
  final to = secretBoundary(text, end, forms, toEnd: true);
  return (
    text: redactAiRepairSecrets(text.substring(from, to), secrets),
    start: from,
    end: to,
  );
}

/// 這次修復現在要遮的秘密，給在背景 worker 裡截短的地方（試抓、看網頁、
/// 試解析、跑程式）帶過去先遮再截；不在 [withAiRepairSecrets] 裡時是空的。
Set<String> get currentAiRepairSecrets =>
    Zone.current[_secretsZoneKey] as Set<String>? ?? const {};

/// 在 [body] 裡 [currentAiRepairSecrets] 是 [secrets]。
Future<T> withAiRepairSecrets<T>(
  Set<String> secrets,
  Future<T> Function() body,
) => runZoned(body, zoneValues: {_secretsZoneKey: secrets});

final Object _secretsZoneKey = Object();

/// 這個書源在記憶體裡現在的 Cookie 值：修復途中規則或網站驗證才寫進來的
/// （[aiRepairSecretsOf] 只在開始時讀一次）。同步讀，每次遮蔽前都看。
Set<String> aiRepairLiveCookieSecrets(Iterable<String> urls) => {
  for (final url in urls)
    for (final value in cookieValuesOf(
      CookieStore().getMemoryCookie(url) ?? '',
    ))
      if (value.trim().length >= minSecretLength) value.trim(),
};
