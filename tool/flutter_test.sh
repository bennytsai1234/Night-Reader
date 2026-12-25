#!/usr/bin/env bash
# 跑 Flutter 測試，輸出只留看得到錯誤的部分：用一般模式（-r expanded），錯誤內容與
# 測試自己印的東西照印；濾掉每項測試的進度行（失敗的 [E] 與最後的總結保留）
# 和 pub 的套件版本清單。不用 -r failures-only：它配 --run-skipped 時會把錯誤一起吞掉。
#
# 整次執行超過 FLUTTER_TEST_WALL（預設 20m，0 是不限）就停掉：元件測試等不到回覆
# 時會一直卡著，--timeout 停不了它。沒跑完時（卡住被停、或測試程序自己掛掉）最後印出
# 當時在跑的那一項。
#
#   tool/flutter_test.sh [flutter test 的參數…]   例：tool/flutter_test.sh test/features/bookmarks
#                                                   FLUTTER_TEST_WALL=60m tool/flutter_test.sh test/frame_budget
#   tool/flutter_test.sh --affected                 只跑受改動影響的檔（tool/affected_tests.dart）
#   HEAVY_TESTS=1 tool/flutter_test.sh …            完整範圍（test/support/heavy.dart）
# 結束碼照 flutter test；超過時間是 124。
#
# 只在同一工作區排隊，等待不計入測試時限。
set -o pipefail
source "$(dirname "$0")/test_resources.sh" || exit 1
if [[ ${1:-} == --affected ]]; then
  shift
  affected=$(dart "$(dirname "$0")/affected_tests.dart") || exit 1
  if [[ -z $affected ]]; then exit 0; fi
  # Git Bash 在 Windows 讀到的行尾是 CRLF。
  mapfile -t affected <<< "${affected//$'\r'/}"
  # Windows 的命令列放不下幾百個檔名；影響這麼廣就跑全部。
  if (( ${#affected[@]} > 200 )); then affected=(); fi
  set -- "$@" "${affected[@]}"
fi
nr_test_slot || exit 1
if [[ $OSTYPE == linux* ]]; then
  nr_args=()
  nr_test_args "$@" || exit $?
  set -- "${nr_args[@]}"
fi
nr_seed_compile_cache || exit $?
wall="${FLUTTER_TEST_WALL:-20m}"
runner=(flutter test -r expanded "$@")
filter_output() {
  awk -v wall="$wall" '
  /available\)$/ { next }
  /^[0-9]+:[0-9]+ \+[0-9]+( ~[0-9]+)?( -[0-9]+)?: / {
    last = $0
    if ($0 ~ /(All tests passed!|All tests skipped\.|Some tests failed\.)$/) done = 1
    if ($0 ~ /\[E\]$/ || done) print
    fflush()
    next
  }
  { print; fflush() }
  END {
    if (!done && last != "") {
      print "flutter_test.sh: 測試沒有跑完（超過 " wall " 會被停掉）。最後在跑："
      print last
    }
  }
'
}
if [[ $OSTYPE == linux* ]]; then
  # timeout 在最外層，整批取消時測試與日誌同屬一個程序群組。
  # 正常逾時只停測試，讓過濾器讀完最後的進度。部分 awk 在磁碟滿時仍
  # 傳回成功，交給 cat 做最後的寫入檢查。兩邊都失敗時優先保留測試碼。
  export -f filter_output
  export wall
  # 有的 timeout 收到 0 會直接執行子命令，不再轉送取消訊號。
  limit=$wall
  if [[ $limit == 0 ]]; then limit=infinity; fi
  exec timeout -k 10s "$limit" bash -c '
    set -o pipefail
    trap : TERM
    "$@" 2>&1 | (trap "" TERM; exec 9>&-; filter_output | cat)
    result=("${PIPESTATUS[@]}")
    if ((result[0] != 0)); then exit "${result[0]}"; fi
    exit "${result[1]}"
  ' "$0" "${runner[@]}"
fi
if [ "$wall" != "0" ]; then
  runner=(timeout -k 10s "$wall" "${runner[@]}")
fi
"${runner[@]}" 2>&1 | filter_output
