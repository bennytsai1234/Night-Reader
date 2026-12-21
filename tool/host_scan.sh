#!/bin/sh
# 公開倉庫只留必要的第三方網域：掃所有追蹤檔裡的網址與網域，不在白名單的列出來。
#
#   sh tool/host_scan.sh [<提交>]
#     不帶提交時掃工作區裡的追蹤檔（含還沒提交的改動），帶提交時掃那個提交。
#     結束碼：0 沒有命中、1 有命中（印出檔案、行號與網域）、2 參數錯或讀不到提交。
#
# 掃兩種寫法：
#   - http、https、ws、wss、ftp 網址的主機，所有檔案都掃。
#   - 裸網域（「a.example.com」）：文字檔（md、json、txt、yaml、xml、plist、csv）整行掃；
#     程式檔與 html 只掃引號裡的字串與註解行，避免把物件的 top 屬性這類程式寫法當成網域。
# 白名單在 tool/host_allowlist.txt，一行一個網域，涵蓋自己與所有子網域。測試與文件
# 用保留網域（.test、.example、.invalid、.localhost、example.com），不寫真實網站。
# 第三方套件原碼、資料表（含公共字尾表官方的測試資料）與二進位檔不掃（見下面的 pathspec）。
#
# 同一批檔案也比對私人名單（真實書源、平台、書名，tool/private_names.sh）：只印檔案與
# 行號，不印名稱。拿不到名單時 PRIVATE_NAME_REQUIRED=1 失敗，其他情況警告後略過。
#
# 測試：sh tool/host_scan_test.sh
set -eu

dir=$(dirname "$0")
. "$dir/private_names.sh"
allow=${HOST_SCAN_ALLOWLIST:-$dir/host_allowlist.txt}
if [ ! -s "$allow" ]; then
  echo "host-scan: 找不到白名單 $allow。" >&2
  exit 2
fi

rev=
if [ $# -gt 1 ]; then
  echo "用法：sh tool/host_scan.sh [<提交>]" >&2
  exit 2
fi
if [ $# -eq 1 ]; then
  if ! rev=$(git rev-parse --verify --quiet "$1^{commit}"); then
    echo "host-scan: 讀不到提交 $1。" >&2
    exit 2
  fi
fi

# 會出現在網域最後一段、真實網站常用的頂級網域。
tlds='com|net|org|io|cn|tw|cc|vip|top|dev|ai|me|info|xyz|club|site|online|co|hk|jp|la|ink|pro|fun|wiki|shop|ltd|tv|biz|us|uk|de|ru|mobi|asia|icu|buzz|cyou|life|space|store|tech|website|win|cfd|xn--[a-z0-9]+'

# git grep 先挑出可能有網域的行，再交給 awk 逐一取出主機比對白名單。用 C 語系：UTF-8
# 語系的 [:alnum:] 把中文字也算進去，「example.com的」就抓不到。
export LC_ALL=C
scan() {
  git grep -I -n "$@" $rev -- . \
    ':(exclude)third_party/' \
    ':(exclude)assets/opencc/' \
    ':(exclude)lib/core/utils/public_suffix_rules.dart' \
    ':(exclude)test/core/utils/public_suffix_test.dart' \
    ':(exclude)lib/core/utils/idna_mapping_table.dart' \
    ':(exclude)tool/host_allowlist.txt'
}
set +e
lines=$(scan -i -E "(https?|wss?|ftp)://|[a-z0-9-]\.($tlds)([^a-z0-9-]|\$)")
status=$?
set -e
if [ "$status" -gt 1 ]; then
  echo "host-scan: git grep 失敗。" >&2
  exit 2
fi

hits=$(printf '%s\n' "$lines" | grep -v '^$' | awk -v rev="$rev" -v tlds="$tlds" -v allowfile="$allow" '
  BEGIN {
    while ((getline entry < allowfile) > 0) {
      sub(/#.*/, "", entry)
      gsub(/[ \t\r]/, "", entry)
      if (entry != "") allowed[tolower(entry)] = 1
    }
    bare = "[a-z0-9][a-z0-9-]*(\\.[a-z0-9-]+)*\\.(" tlds ")"
  }
  function private_ip(h,   a, n) {
    # 本機位址的簡寫、八進位與十六進位寫法（127.1、0177.0.0.1、0x7f.0.0.1）。
    if (h ~ /^(127|0177|0x7f)(\.[0-9a-fx]+)*$/) return 1
    n = split(h, a, ".")
    if (n != 4) return 0
    if (h !~ /^[0-9.]+$/) return 0
    if (a[1] == 10 || a[1] == 127 || a[1] == 0) return 1
    if (a[1] == 192 && a[2] == 168) return 1
    if (a[1] == 169 && a[2] == 254) return 1
    if (a[1] == 172 && a[2] >= 16 && a[2] <= 31) return 1
    # 文件用的保留位址（RFC 5737）。
    if (a[1] == 192 && a[2] == 0 && a[3] == 2) return 1
    if (a[1] == 198 && a[2] == 51 && a[3] == 100) return 1
    if (a[1] == 203 && a[2] == 0 && a[3] == 113) return 1
    return 0
  }
  function is_allowed(h,   rest) {
    if (private_ip(h)) return 1
    # 任一段是「example」（或 IDN 的「例子」）的是範例網域：公共字尾的測試要用真的
    # 字尾（example.com.cn、例子.中国），保留網域做不到。
    if (("." h ".") ~ /\.(example|xn--fsqu00a|\344\276\213\345\255\220)\./) return 1
    rest = h
    while (1) {
      if (rest in allowed) return 1
      if (index(rest, ".") == 0) return 0
      sub(/^[^.]*\./, "", rest)
    }
  }
  function report(h) {
    h = tolower(h)
    sub(/\.+$/, "", h)
    if (h == "" || index(h, ".") == 0 && h != "localhost") return
    if (h ~ /^\./ || h ~ /\.\./) return
    # 程式寫法：書源規則（class.info@text）、Rhino 的 Java 類別、設定鍵。
    if (h ~ /^(class|id|tag|text|java|javax|packages|android|systemuioverlay)\./) return
    if (h == "sync.space") return
    if (is_allowed(h)) return
    print file ":" ln ": " h
  }
  # 中文標點（、。「」，：；（）這類）接在網址後面時不算主機的一部分。
  function cut_cjk(h,   i) {
    i = index(h, "\343\200"); if (i > 0) h = substr(h, 1, i - 1)
    i = index(h, "\357\274"); if (i > 0) h = substr(h, 1, i - 1)
    i = index(h, "\357\275"); if (i > 0) h = substr(h, 1, i - 1)
    return h
  }
  function scan_bare(s,   m, before, after) {
    while (match(tolower(s), bare)) {
      m = substr(s, RSTART, RLENGTH)
      before = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""
      after = substr(s, RSTART + RLENGTH, 2)
      s = substr(s, RSTART + RLENGTH)
      # 「java.net.URL」「x.com.dart」這類後面還接著一段的，是程式名稱或檔名，不是網域。
      if (after ~ /^\.[A-Za-z0-9_]/) continue
      if (after ~ /^[A-Za-z0-9_]/) continue
      if (before ~ /[A-Za-z0-9_$]/) continue
      # 網域照慣例寫小寫；「RequestLog.live」「Runner.app」這類有大寫的是程式名稱。
      if (m ~ /[A-Z]/) continue
      report(m)
    }
  }
  {
    line = $0
    if (rev != "") line = substr(line, length(rev) + 2)
    p = index(line, ":"); file = substr(line, 1, p - 1); line = substr(line, p + 1)
    p = index(line, ":"); ln = substr(line, 1, p - 1); text = substr(line, p + 1)

    # 網址參數裡編碼過的「%2F%2F」先還原，裡面的網址照樣掃。
    s = text
    gsub(/%2[Ff]/, "/", s)
    gsub(/%3[Aa]/, ":", s)
    rest = ""
    # 只看 scheme 的結尾：Dart 字串裡的「\thttp://」前面黏著跳脫字元。
    while (match(tolower(s), /(https?|wss?|ftp):\/\/[^ \t"\047`<>()\\|]*/)) {
      u = substr(s, RSTART, RLENGTH)
      rest = rest substr(s, 1, RSTART - 1) " "
      s = substr(s, RSTART + RLENGTH)
      h = u
      sub(/^[^:]*:\/\//, "", h)
      sub(/[\/?#].*/, "", h)
      sub(/^.*@/, "", h)
      h = cut_cjk(h)
      # 範本裡的變數（${host}、{{host}}、$host、%s）不是網域。
      if (h ~ /[$%{}\[\]*,;]/) continue
      sub(/:.*/, "", h)
      report(h)
    }
    rest = rest s

    lower = tolower(file)
    if (lower ~ /\.(md|json|txt|ya?ml|xml|plist|csv|arb)$/) {
      scan_bare(rest)
      next
    }
    # 程式檔：註解行整行掃，其他行只掃引號裡的字串。
    t = rest
    sub(/^[ \t]+/, "", t)
    if (t ~ /^(\/\/|\/\*|\*|#|<!--)/) { scan_bare(t); next }
    n = split(rest, parts, "\047")
    for (i = 2; i <= n; i += 2) scan_bare(parts[i])
    n = split(rest, parts, "\"")
    for (i = 2; i <= n; i += 2) scan_bare(parts[i])
    p = index(rest, "//")
    if (p > 0) scan_bare(substr(rest, p))
  }
')


names=$(mktemp)
trap 'rm -f "$names"' EXIT
name_hits=
if private_names "$names"; then
  set +e
  # 只留「檔案:行號」，名稱本身不印（CI 紀錄是公開的）。
  name_hits=$(scan -i -F -f "$names" | awk -v rev="$rev" '{
    if (rev != "") $0 = substr($0, length(rev) + 2)
    p = index($0, ":"); file = substr($0, 1, p - 1); rest = substr($0, p + 1)
    p = index(rest, ":"); print file ":" substr(rest, 1, p - 1)
  }')
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    echo "host-scan: 比對私人名單失敗。" >&2
    exit 2
  fi
elif ! private_names_missing host-scan; then
  exit 1
fi

failed=0
if [ -n "$hits" ]; then
  printf '%s\n' "$hits" | sed 's/^/host-scan: /'
  echo "host-scan: 上面的網域不在 tool/host_allowlist.txt。測試、文件與註解改用 .test、.example 或 example.com 這類保留網域；App 功能必需的服務才加進白名單。" >&2
  failed=1
fi
if [ -n "$name_hits" ]; then
  printf '%s\n' "$name_hits" | sed 's/^/host-scan: /; s/$/: 私人名單上的名稱/'
  echo "host-scan: 上面幾行有私人名單上的名稱（真實書源、平台或書名），改成虛構的名稱或通用描述。" >&2
  failed=1
fi
exit "$failed"
