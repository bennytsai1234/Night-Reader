#!/usr/bin/env bash
# 在限速的模擬器上把常用操作各錄一次（ADR 0096，docs/agents/emulator.md「找卡頓」）。
# 開始前停在書架、書架第一本是要讀的書；每個場景存成 $OUT/scene-名稱-輪次.pftrace。
#
# 用法：tool/phone_trace/emulator_round.sh 輪次 [場景…]（不給場景就全錄）
# 要先設好 ANDROID_SERIAL、NR_PACKAGE、PY、OUT（見 scene.sh）；NR_STEPS 換步驟檔資料夾。
# reader <書首參考圖> 在新目錄交錯錄向前、往返各三輪。NR_CPU=1 只錄一場診斷。
set -eo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" = reader ]; then
  shift
  exec python3 "$here/reader_capture.py" "$@"
fi
round="$1"; shift
want=" $* "
"$here/emulator_throttle.sh" check
scene() {
  local name="$1" dur="$2"
  if [ "$want" != "  " ] && [[ "$want" != *" $name "* ]]; then return; fi
  echo "[$(date +%H:%M:%S)] 第 $round 輪 $name"
  local report status
  report=$("$here/scene.sh" "$name-$round" "${NR_STEPS:-$here/steps-emulator}/$name.txt" "$dur" 2>&1) || {
    status=$?
    printf '%s\n' "$report" >&2
    exit "$status"
  }
  grep -E '^(明顯|輕微)|追蹤裡沒有' <<< "$report"
}
move() { adb shell "$1" < /dev/null; sleep "${2:-1.5}"; }

scene v-cold8 14000
scene r-menu 8000
scene r-toc 8000
scene r-layout 8000
scene r-scroll 8000
scene r-jump 10000
scene r-back 8000
scene s-tabs 8000
scene s-scroll 8000
scene s-longpress 8000
scene d-toc 10000
scene s-search 8000
scene x-explore 16000
move 'input tap 708 2256'
scene m-prefs 8000
scene m-appearance 8000
scene m-sources 8000
scene m-sources-scroll 12000
move 'input tap 184 2256'
scene v-tabs 14000
move 'input keyevent BACK' 2
