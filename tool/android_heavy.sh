#!/usr/bin/env bash
# 發正式版前的重型模擬器檢查：從上一個正式版帶著書架與閱讀進度升級、強制關掉再開，
# 最後斷網隨機亂點，確認書還在、沒有崩潰日誌。每一段印出過或沒過。
#
#   tool/android_heavy.sh <apk> <輸出資料夾> <上一個正式版的 apk>
#
# 亂點的種子印在紀錄裡，HEAVY_SEED 設成第一輪的數字就能重跑。
set -uo pipefail

apk=$1
out=$2
previous=$3
root=$(cd "$(dirname "$0")/.." && pwd)
package=com.inkpage.reader
files="/sdcard/Android/data/$package/files"
seed=${HEAVY_SEED:-$RANDOM}
mkdir -p "$out"

fail() {
  echo "::error::$1"
  adb exec-out screencap -p > "$out/heavy-last.png" || true
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 &&
    adb pull /sdcard/ui.xml "$out/heavy-ui.xml" >/dev/null 2>&1
  adb logcat -d -t 2000 > "$out/heavy-logcat.txt" || true
  exit 1
}

walk() {
  (cd "$out" && maestro test "$root/.maestro/$1.yaml") || fail "$2"
  echo "== 過：$3"
}

# 真的停下來才算：沒停的話，接下來的開啟只是把還在跑的 App 帶回前景。
force_stop() {
  adb shell am force-stop "$package" || fail "停不掉夜讀"
  for _ in $(seq 10); do
    [[ -z $(adb shell pidof "$package") ]] && return
    sleep 1
  done
  fail "停不掉夜讀"
}

network() {
  adb shell svc wifi "$1" && adb shell svc data "$1" || fail "切換不了模擬器的網路"
}

go_offline() {
  network disable
  for _ in $(seq 20); do
    adb shell dumpsys connectivity | grep -q 'Active default network: none' && return
    sleep 1
  done
  fail "模擬器的網路關不掉"
}

# 夜讀自己寫的崩潰日誌，加上系統的崩潰紀錄（原生程式崩潰時 App 來不及寫日誌）。
no_crash() {
  local listing name crashed=0
  adb logcat -b crash -d > "$out/heavy-crash.txt" || fail "讀不到系統的崩潰紀錄"
  if grep -q "$package" "$out/heavy-crash.txt"; then crashed=1; fi
  listing=$(adb shell "ls -1 $files") || fail "無法檢查崩潰日誌"
  while IFS= read -r name; do
    name=${name%$'\r'}
    [[ $name == crash-*.log ]] || continue
    adb pull "$files/$name" "$out/" >/dev/null || true
    crashed=1
  done <<< "$listing"
  (( ! crashed )) || fail "$1有崩潰紀錄"
  echo "== 過：$1沒有崩潰紀錄"
}

adb logcat -b crash -c || fail "清不掉系統的崩潰紀錄"
adb install "$previous" || fail "上一個正式版裝不上"
walk bookshelf "上一個正式版未能進入書架" "上一個正式版裝好、開過一次"

# 一本三章的書，用「以夜讀開啟」交給它。書名與章名用簡繁同形的字；第一章短，幾下就讀到
# 第二章，第二章夠長，多翻幾下也還在裡面。
book="$out/山中月.txt"
chapter() {
  printf '%s\n' "$1"
  for line in $(seq "$2"); do
    printf '　　山路在月光下一直往前，走的人不急著回家，這是他走的 %s 里路。\n' "$line"
  done
}
{ echo; chapter '第一章 入山' 8; chapter '第二章 月出' 80; chapter '第三章 下山' 8; } > "$book"
adb push "$book" "$files/山中月.txt" || fail "書放不進模擬器"
adb shell am start -a android.intent.action.VIEW -t text/plain \
  -d "file://$files/%E5%B1%B1%E4%B8%AD%E6%9C%88.txt" -n "$package/.MainActivity" ||
  fail "書交不給夜讀"
walk heavy-seed "上一個正式版加不進書、或讀不了" "上一個正式版加入一本書、讀了幾頁"

force_stop
adb install -r "$apk" || fail "這一版蓋不上去"
walk heavy-check "升級之後書不見了或打不開" "升級之後書還在、打得開"

force_stop
walk heavy-check "強制關掉再開，書不見了或打不開" "強制關掉再開，書還在、打得開"
no_crash "升級與重開"

# 斷網亂點：不連到外面，也順便走過沒有網路的樣子。
go_offline
# 系統的下拉面板會蓋住夜讀，接著全點在面板上，所以先鎖住。分三輪，每輪都重新回到夜讀。
adb shell cmd statusbar send-disable-flag statusbar-expansion || fail "鎖不住下拉面板"
for round in 0 1 2; do
  echo "== 亂點第 $((round + 1)) 輪，種子：$((seed + round))"
  adb shell monkey -p "$package" -s "$((seed + round))" --throttle 150 \
    --pct-touch 60 --pct-motion 25 --pct-nav 5 --pct-majornav 5 --pct-appswitch 5 \
    --pct-syskeys 0 --pct-anyevent 0 -v "${HEAVY_EVENTS:-1000}" > "$out/monkey-$round.txt" 2>&1 ||
    fail "隨機亂點時閃退或沒有回應（種子 $((seed + round))）"
  grep -q 'Monkey finished' "$out/monkey-$round.txt" || fail "隨機亂點沒有做完（種子 $((seed + round))）"
  adb exec-out screencap -p > "$out/monkey-$round.png" || true
  adb shell dumpsys window | grep -m1 mCurrentFocus || true
done
adb shell cmd statusbar send-disable-flag none
network enable
no_crash "隨機亂點之後"
