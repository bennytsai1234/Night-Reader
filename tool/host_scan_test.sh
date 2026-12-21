#!/bin/sh
# tool/host_scan.sh 的測試：在暫存的 Git repo 裡放各種寫法的檔案。CI 在掃描前先跑。
# 執行：sh tool/host_scan_test.sh
# 測資裡的網域與名稱執行時才組出來，這支檔案本身不會被掃描抓到。
set -eu

tool="$(cd "$(dirname "$0")" && pwd)/host_scan.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1" >&2
  failures=$((failures + 1))
}

com=com
cn=cn
ai=ai
top=top
app=app
public_ip=8.8.8.$((4 + 4))
real="novel-site.$com"
fake_name='示範書城'

repo="$work/repo"
git init -q "$repo"
g() { git -C "$repo" -c user.name=test -c user.email=test@example.com "$@"; }
printf '%s\n' '# 測試用白名單' 'test' 'example' 'example.com' "service.$ai" >"$work/allow.txt"
export HOST_SCAN_ALLOWLIST="$work/allow.txt"
PRIVATE_NAME_LIST=$fake_name
PRIVATE_NAME_FILE=$work/no-names.txt
PRIVATE_NAME_REQUIRED=
export PRIVATE_NAME_LIST PRIVATE_NAME_FILE PRIVATE_NAME_REQUIRED

# put <路徑> <內容>：寫一個檔、只追蹤它（其他測資先清掉）。
put() {
  g rm -q -r --cached --ignore-unmatch . >/dev/null
  find "$repo" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  mkdir -p "$repo/$(dirname "$1")"
  printf '%s\n' "$2" >"$repo/$1"
  g add -A
}
scan() { (cd "$repo" && sh "$tool" "$@"); }

# expect_hit <名稱> <預期命中的網域或字樣>：要失敗，輸出要有那一段。
expect_hit() {
  if out=$(scan 2>&1); then
    fail "$1"
    printf '  沒有命中，預期 %s\n' "$2" >&2
  elif printf '%s\n' "$out" | grep -qF -- "$2"; then
    pass "$1"
  else
    fail "$1"
    printf '  預期 %s，實際：\n%s\n' "$2" "$out" >&2
  fi
}
expect_clean() {
  if out=$(scan 2>&1); then pass "$1"; else
    fail "$1"
    printf '%s\n' "$out" >&2
  fi
}

# ---- 網址 ----

put lib/a.dart "final url = 'https://www.$real/book/1';"
expect_hit '網址：程式裡的網址主機不在白名單' "lib/a.dart:1: www.$real"
put lib/a.dart "final url = 'https://shelf.test/x'; final b = 'https://cdn.example.com/y';"
expect_clean '網址：保留網域與白名單的子網域通過'
put lib/a.dart "final url = 'https://api.service.$ai/v1';"
expect_clean '網址：白名單涵蓋子網域'
put lib/a.dart "final url = 'https://www.example.$cn/x';"
expect_clean '網址：任一段是 example 的範例網域通過'
put test/a.dart "toRequestUrl(' \\thttp://www.$real \\n');"
expect_hit '網址：Dart 字串裡跳脫字元黏著 http 也抓得到' "www.$real"
put test/a.dart "'legado://import?url=https%3A%2F%2Fwww.$real%2Fa.json'"
expect_hit '網址：編碼過的網址參數也抓得到' "www.$real"
put test/a.dart "'https://\${host}/x', 'http://%s/y', 'https://{{host}}/z'"
expect_clean '網址：範本變數不算網域'
put test/a.dart "'http://192.168.1.5/', 'http://10.0.0.1:8080/', 'http://127.1/', 'http://0x7f.0.0.1/', 'http://192.0.2.7/'"
expect_clean '網址：私有、本機與文件用的 IP 通過'
put test/a.dart "'http://$public_ip/'"
expect_hit '網址：公開 IP 要換成文件用的位址' "$public_ip"
put test/a.dart "'content://com.android.externalstorage.documents/tree'"
expect_clean '網址：不是 http 類的 scheme 不算'

# ---- 裸網域 ----

put docs/a.md "書源在 www.$real 上。"
expect_hit '裸網域：說明文件整行掃' "www.$real"
put docs/a.md "書源在 $real的搜尋頁。"
expect_hit '裸網域：後面直接接中文也抓得到' "$real"
put docs/a.md "書源在 novel-site.$app 上。"
expect_hit '裸網域：常見頂級網域（app 這類）也抓' "novel-site.$app"
put docs/a.md "看 README.md 與 java.net.URLEncoder。"
expect_clean '裸網域：檔名與後面還接一段的程式名稱不算'
put lib/a.dart "final top = rect.$top + box.$top;"
expect_clean '裸網域：程式碼本身不掃（物件的 top 屬性這類）'
put lib/a.dart "const site = '$real';"
expect_hit '裸網域：程式字串裡的網域' "lib/a.dart:1: $real"
put lib/a.dart "// 例如 $real 的搜尋頁"
expect_hit '裸網域：程式註解裡的網域' "$real"
put lib/a.dart "/// [RequestLog.live] 與 Runner.app"
expect_clean '裸網域：有大寫的程式名稱不算'
put lib/a.dart "expect(rule.getString(r'class.info@text'), x); const key = 'sync.space';"
expect_clean '裸網域：書源規則與設定鍵不算'
put lib/a.dart "final s = '第 \${command.page} 頁';"
expect_clean '裸網域：字串範本裡的變數不算'
put ios/a.plist "<string>io.flutter.flutter.$app</string>"
expect_clean '裸網域：反過來寫網域的 App 識別碼不算'

# ---- 範圍 ----

put third_party/pkg/a.md "見 https://www.$real/"
expect_clean '範圍：第三方套件不掃'
put lib/a.dart "final url = 'https://www.$real/';"
g commit -q -m one
bad=$(g rev-parse HEAD)
printf '%s\n' "final url = 'https://shelf.test/';" >"$repo/lib/a.dart"
expect_clean '範圍：不帶提交時掃工作區'
if out=$(scan "$bad" 2>&1); then
  fail '範圍：帶提交時掃那個提交'
elif printf '%s\n' "$out" | grep -qF "lib/a.dart:1: www.$real"; then
  pass '範圍：帶提交時掃那個提交'
else
  fail '範圍：帶提交時掃那個提交'
  printf '%s\n' "$out" >&2
fi
if scan no-such-commit >/dev/null 2>&1; then fail '參數：讀不到提交時結束碼 2'; else
  [ $? -eq 2 ] && pass '參數：讀不到提交時結束碼 2' || fail '參數：讀不到提交時結束碼 2'
fi

# ---- 私人名單 ----

put test/a.dart "const name = '${fake_name}（優+）';"
expect_hit '名單：追蹤檔裡有名單上的名稱' 'test/a.dart:1: 私人名單上的名稱'
if out=$(scan 2>&1) || printf '%s\n' "$out" | grep -qF "$fake_name"; then
  fail '名單：輸出不印名稱本身'
else pass '名單：輸出不印名稱本身'; fi
if out=$(PRIVATE_NAME_LIST= scan 2>&1) && printf '%s\n' "$out" | grep -q '警告'; then
  pass '名單：拿不到名單時警告、照樣通過'
else
  fail '名單：拿不到名單時警告、照樣通過'
  printf '%s\n' "$out" >&2
fi
if PRIVATE_NAME_LIST= PRIVATE_NAME_REQUIRED=1 scan >/dev/null 2>&1; then
  fail '名單：要求名單時拿不到就失敗'
else pass '名單：要求名單時拿不到就失敗'; fi
printf '\r\n%s\r\n\n' "$fake_name" >"$work/names.txt"
if PRIVATE_NAME_LIST= PRIVATE_NAME_FILE="$work/names.txt" scan >/dev/null 2>&1; then
  fail '名單：讀名單檔，CR 與空行不影響'
else pass '名單：讀名單檔，CR 與空行不影響'; fi
put test/a.dart "const name = '別的書城';"
expect_clean '名單：空行不會讓每一行都命中'

if [ "$failures" -ne 0 ]; then
  echo "host_scan_test: $failures 項失敗" >&2
  exit 1
fi
echo "host_scan_test: 全部通過"
