#!/usr/bin/env bash
# 量改動前後每一幀的成本（ADR 0018、CODING_STANDARDS.md「動畫」）。
#
#   bash tool/frame_budget_compare.sh <改前的提交> <test/frame_budget/ 的測試檔>...
#
# 例：bash tool/frame_budget_compare.sh origin/beta test/frame_budget/reader_interactions_frame_budget_test.dart
#
# 把 <改前的提交> 開在暫時的 worktree，和目前的工作目錄（含還沒 commit 的改動）各跑一次，
# 印出一張 Markdown 表：每個情境動畫在動的時候超過上限（電腦 8ms）的幀數（ADR 0036）、
# 取樣幀數、主執行緒時間合計、最忙一幀、重建元件數（合計／單幀最多），FRAME_GC=1 時再加上動畫中
# 舊生區回收停頓次數。動畫中量到多少就和 8ms 比，不換算成手機；點下去的那一幀與預留停頓
# 不算進幀數；最大一幀降了但還超過，一樣是掉幀，表上不列。重建元件數和舊生區回收停頓跟
# 機器快慢無關：動畫自己的 AnimatedBuilder 每幀一～十幾個是預期，上百個才是動畫中在重建
# 整頁或整組內容。表可以直接貼進 commit message。測試檔路徑相對於 repo 根目錄；改前沒有
# 的測試檔只跑改後，改前的量測工具還不會印這個數字時那一格是「—」。測試沒有全過就停下來，
# 不印表。
#
# 第一次量測時（Linux）測試會讀 CPU 的頻率上限與加速，受限時印一行 FRAME_ENV；這裡
# 從兩邊的 log 取出來印在表上方。改前的版本還不會印時，開跑前用 shell 讀一次系統的
# 同一組檔案寫進輸出資料夾，summarize 事後重印也從那裡取，不重讀 /sys。
#
# 數字有疑問時，先看完整輸出定位那幾幀的工作，必要時交錯複測。
# 要證明某個掉幀修好了（同一份程式這次 4 幀、下次 0 幀的那種），用 FRAME_REPEAT=N
# 改前改後輪流各跑 N 次，表上每一格列出每一次的數字。
#
# - 只有交錯計時期間與其他量測互斥，錄影與組頁不占計時鎖。電腦上還有其他
#   flutter_tester 在跑（別人直接跑 flutter test）時只提醒，數字可能偏高；不結束任何程序。
# - FRAME_ATTRIBUTE=1 照樣傳下去，但歸因本身會讓數字變大，只拿來找是誰，不拿來比前後。
# - FRAME_GC=1、FRAME_CPU=1 照樣傳下去，並替 flutter test 加上它們要的 --enable-vmservice。
# - FRAME_SIZE、FRAME_THEME（dark 時用深色跑，`app_harness.dart`）等其他環境變數照樣傳給測試。
# - FRAME_BASE_TESTS=head 時改前也用目前的 test/support/ 與這幾個測試檔（見下面）。
# - FRAME_VIEW=1 時量完再各錄一次影（FRAME_RECORD，`test/support/frame_budget.dart`），
#   做成改前改後並排的頁面 `view.html`（`tool/frame_viewer/compare.py`）放在最後印出的資料夾，
#   交給 html_preview、html_render 放進對話。錄影每幀多 0.3–0.5ms，表上的數字照不錄影那次
#   （兩次都開 --enable-vmservice）；資料庫結果早一幀晚一幀就走不同路的情境，錄影和量測可能
#   一次有動畫、一次沒有，頁面會標出來；
#   原始畫面（一段約 0.3–1GB）放在 FRAME_VIEW_DIR（沒設時 Windows 有 D 槽用 D:/nr-motion，
#   其餘用輸出資料夾），做完頁面就刪；FRAME_VIEW_KEEP=1 時留著，改頁面時直接拿來重做。改前還沒有錄影開關時，錄影那次借用目前的量測工具。
# - 兩邊的完整輸出（base.log、head.log；FRAME_REPEAT 時第 2 次起是 base-2.log、head-2.log…）
#   留在最後印出的資料夾，看每一幀的細節用；看完刪掉。
#
#   bash tool/frame_budget_compare.sh summarize <資料夾>
#     只重印那個資料夾裡各次 base、head 輸出的對照表。
#
# 測試：sh tool/frame_budget_compare_test.sh
set -euo pipefail

# 從 describeFrames 的摘要（「<情境>：N 幀，…，主執行緒合計 Tms」與下一行「  動畫中…
# 最大 Jms（第 n 幀）、超過 8ms 的 K 幀、重建元件合計 R 個、最多 M 個…」）收集兩邊的
# K、T、J、R／M 與舊生區回收停頓次數，印成對照表。改前的量測工具還是舊格式（印的是
# 「超過 4.2ms 的 N 幀（排版切片照實算後 K 幀）」、「最忙一幀（judged）」）時，超過幀數
# 那一格是「—」，不把 4.2ms 的數字當成 8ms 的；主執行緒合計、最忙一幀、重建元件數與
# 舊生區回收停頓照常讀。還沒印的欄位是「—」。
summarize() {
  local dir=$1 logs=() side log i fallback=""
  for log in "$dir"/failed-{head,base}*.log; do
    [ -f "$log" ] || continue
    echo "有未通過的量測 $log，不能彙整" >&2
    return 1
  done
  # 改前沒有這些測試檔時只有改後的 log；一份都沒有時 awk 會改讀標準輸入，先擋下來。
  # 同一邊跑了好幾次（FRAME_REPEAT）時照次序排，每一格照次序列出每一次的數字。
  for side in base head; do
    for ((i = 1; ; i++)); do
      log="$dir/$side.log"
      [ "$i" -gt 1 ] && log="$dir/$side-$i.log"
      [ -f "$log" ] || break
      logs+=("$log")
    done
    for log in "$dir/$side"-[0-9]*.log; do
      [ -f "$log" ] || continue
      local round=${log##*-}
      round=${round%.log}
      if [[ ! $round =~ ^[1-9][0-9]*$ ]] || ((round < 2 || round >= i)); then
        echo "$log 的輪次不連續或編號無效" >&2
        return 1
      fi
    done
  done
  if [ ${#logs[@]} -eq 0 ]; then
    echo "$dir 裡沒有 base.log 或 head.log" >&2
    return 1
  fi
  # 舊版改前印不出 FRAME_ENV 時，用開跑前讀好的一份補在表上方。
  if [ -f "$dir/frame-env" ]; then
    fallback=$(cat "$dir/frame-env")
  fi
  LC_ALL=C awk -v base_env="$fallback" '
    function cell(side, label) { if ((side, label) in over) return over[side, label]; return "—" }
    function put(side, label, value) {
      if ((side, label) in over) over[side, label] = over[side, label] "、" value; else over[side, label] = value
    }
    function frameCell(side, label) { if ((side, label) in frames) return frames[side, label]; return "—" }
    function sumCell(side, label) { if ((side, label) in sum) return sum[side, label]; return "—" }
    function peakCell(side, label) { if ((side, label) in peak) return peak[side, label]; return "—" }
    function rebuiltCell(side, label) { if ((side, label) in rebuilt) return rebuilt[side, label]; return "—" }
    function oldGcCell(side, label) { if ((side, label) in oldgc) return oldgc[side, label]; return "—" }
    FNR == 1 { side = FILENAME ~ /\/base(-[0-9]+)?\.log$/ ? "base" : "head"; split("", occ); label = "" }
    /^FRAME_ENV / {
      if (!(side in env)) env[side] = $0
      next
    }
    match($0, /：[0-9]+ 幀，中位數 [0-9.]+ms，最大 [0-9.]+ms，/) {
      label = substr($0, 1, RSTART - 1)
      # 同一次輸出裡同名的情境（例如來回兩次「發現→書架」）照出現順序分開。
      if (++occ[label] > 1) label = label "（第 " occ[label] " 次）"
      valid[FILENAME] = 1
      n = substr($0, RSTART + length("："), RLENGTH)
      sub(/ .*/, "", n)
      if ((side, label) in frames) frames[side, label] = frames[side, label] "、" n; else frames[side, label] = n
      if (!(label in seen)) { seen[label] = 1; order[++count] = label }
      if (match($0, /主執行緒合計 [0-9.]+ms/)) {
        t = substr($0, RSTART, RLENGTH)
        gsub(/[^0-9.]+/, "", t)
        if ((side, label) in sum) sum[side, label] = sum[side, label] "、" t; else sum[side, label] = t
      }
      next
    }
    label != "" && /^  動畫中/ {
      # 只看「動畫中」這一段：最忙一幀與超過上限的幀數都從這裡取，靜止時的不算。
      line = $0
      sub(/；靜止時.*/, "", line)
      if (match(line, /最大 [0-9.]+ms/)) {
        v = substr(line, RSTART, RLENGTH)
        sub(/^最大 /, "", v)
        sub(/ms$/, "", v)
        if ((side, label) in peak) peak[side, label] = peak[side, label] "、" v; else peak[side, label] = v
      }
      if (match(line, /超過 8(\.0)?ms 的 [0-9]+ 幀/)) {
        v = substr(line, RSTART, RLENGTH)
        sub(/^超過 8(\.0)?ms 的 /, "", v)
        sub(/ 幀$/, "", v)
        put(side, label, v)
      }
      # 整段沒有動畫在動的幀時，摘要只印「0 幀」。
      if (line ~ /（不含點下去後的第 0 幀） 0 幀$/) put(side, label, 0)
    }
    label != "" && match($0, /重建元件合計 [0-9]+ 個、最多 [0-9]+ 個/) {
      s = substr($0, RSTART, RLENGTH)
      total = s
      sub(/^重建元件合計 /, "", total)
      sub(/ 個、最多.*/, "", total)
      most = s
      sub(/^.*最多 /, "", most)
      sub(/ 個$/, "", most)
      v = total "／" most
      if ((side, label) in rebuilt) rebuilt[side, label] = rebuilt[side, label] "、" v; else rebuilt[side, label] = v
    }
    label != "" && match($0, /動畫中舊生區回收停頓 [0-9]+ 次/) {
      v = substr($0, RSTART, RLENGTH)
      gsub(/[^0-9]+/, "", v)
      if ((side, label) in oldgc) oldgc[side, label] = oldgc[side, label] "、" v; else oldgc[side, label] = v
      gcColumn = 1
    }
    END {
      for (i = 1; i < ARGC; i++) {
        if (!(ARGV[i] in valid)) {
          print ARGV[i] " 沒有 describeFrames 的摘要行" > "/dev/stderr"
          exit 1
        }
      }
      if (!("base" in env) && base_env != "") env["base"] = base_env
      if ("base" in env) print "改前 " env["base"]
      if ("head" in env) print "改後 " env["head"]
      header = "| 情境 | 動畫中超過 8ms 的幀 改前 → 改後 | 主執行緒合計（ms） 改前 → 改後 | 動畫中最忙一幀（ms） 改前 → 改後 | 動畫中重建元件數（合計／單幀最多） 改前 → 改後 |"
      separator = "|---|---|---|---|---|"
      if (gcColumn) {
        header = header " 動畫中舊生區回收停頓（次） 改前 → 改後 |"
        separator = separator "---|"
      }
      print header " 取樣幀數 改前 → 改後 |"
      print separator "---|"
      for (i = 1; i <= count; i++) {
        l = order[i]
        row = sprintf("| %s | %s → %s | %s → %s | %s → %s | %s → %s |", l, cell("base", l), cell("head", l), sumCell("base", l), sumCell("head", l), peakCell("base", l), peakCell("head", l), rebuiltCell("base", l), rebuiltCell("head", l))
        if (gcColumn) row = row sprintf(" %s → %s |", oldGcCell("base", l), oldGcCell("head", l))
        print row " " frameCell("base", l) " → " frameCell("head", l) " |"
      }
    }
  ' "${logs[@]}"
}

if [ "${1:-}" = summarize ]; then
  summarize "$2"
  exit
fi

if [ $# -lt 2 ]; then
  sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi
ref=$1
shift
files=()

source "$(dirname "$0")/test_resources.sh"
root=$(git rev-parse --show-toplevel)
cd "$root"
root=$(pwd -P)
for f in "$@"; do
  if [ ! -f "$f" ]; then
    echo "改後找不到測試檔 $f" >&2
    exit 2
  fi
  path=$(cd -P -- "$(dirname -- "$f")" && pwd -P)/$(basename -- "$f")
  if [[ $path != "$root/"* ]]; then
    echo "測試檔不在專案內 $f" >&2
    exit 2
  fi
  files+=("${path#"$root/"}")
done
repeat=${FRAME_REPEAT:-1}
case $repeat in
  '' | *[!0-9]* | 0*)
    echo "FRAME_REPEAT 要是正整數：$repeat" >&2
    exit 2
    ;;
esac
base_commit=$(git rev-parse --verify "$ref^{commit}")
nr_test_storage
if [[ ${FRAME_VIEW:-} == 1 && -n ${FRAME_VIEW_DIR:-} ]]; then
  FRAME_VIEW_DIR=$(nr_disk_dir "$FRAME_VIEW_DIR")
fi
tmp=${TMPDIR:-/tmp}
lock="$tmp/night-reader-frame-budget.lock"
out=$(mktemp -d "$tmp/nr-frame-budget-XXXXXX")
base="$out/base"

# 改前的版本還不會印 FRAME_ENV 時，開跑前讀一次機器的頻率上限與加速（只讀，
# 不改系統設定），寫進輸出資料夾；summarize 事後從這裡補在表上方，不重讀。
frame_env_line() {
  local best_num=0 best_den=0 best_ratio=0 online part from to cpu file den num boost="" parts=()
  online=$(cat /sys/devices/system/cpu/online 2>/dev/null || true)
  for part in ${online//,/ }; do
    from=${part%-*}
    to=${part#*-}
    if [ "$to" = "$part" ]; then to=$from; fi
    case $from$to in '' | *[!0-9]*) continue ;; esac
    for ((cpu = from; cpu <= to; cpu++)); do
      file="/sys/devices/system/cpu/cpu$cpu/cpufreq/scaling_max_freq"
      [ -r "$file" ] || continue
      den="${file%/scaling_max_freq}/cpuinfo_max_freq"
      [ -r "$den" ] || continue
      num=$(cat "$file" 2>/dev/null) || continue
      den=$(cat "$den" 2>/dev/null) || continue
      [ -n "$num" ] && [ -n "$den" ] && [ "$den" -gt 0 ] || continue
      if [ $((num * 1000000 / den)) -gt "$best_ratio" ]; then
        best_ratio=$((num * 1000000 / den))
        best_num=$num
        best_den=$den
      fi
    done
  done
  if [ -r /sys/devices/system/cpu/cpufreq/boost ]; then
    boost=$(cat /sys/devices/system/cpu/cpufreq/boost 2>/dev/null)
  fi
  local limited=0
  if [ "$best_den" -gt 0 ] && [ "$best_num" -lt "$best_den" ]; then
    parts+=("頻率上限 ${best_num}／${best_den}（$((best_num * 100 / best_den))%）")
    limited=1
  fi
  case $boost in
    0)
      parts+=("加速關閉")
      limited=1
      ;;
    1)
      if [ "$limited" -eq 1 ]; then
        parts+=("加速開啟")
      fi
      ;;
  esac
  # 頻率有上限或加速關閉才印；只有加速開啟不是受限。
  [ "$limited" -eq 1 ] || return 0
  local IFS='、'
  echo "FRAME_ENV ${parts[*]}：超過 8ms 的幀數會偏高，只比同一時段的改前改後"
}
frame_env_line > "$out/frame-env"

release_timing() {
  if [[ $(cat "$lock/owner" 2>/dev/null) == "$owner" ]]; then
    rm -rf "$lock"
  fi
}
release_build() {
  if [[ $building == 1 ]]; then
    nr_release_build_slot "$root"
    building=0
  fi
}
building=0

# 清理在 set -e 底下也要每一步都做到：worktree 刪不掉時照樣放掉鎖。
cleanup() {
  set +e
  release_timing
  release_build
  if [ -d "$base" ] && ! git worktree remove --force "$base" 2>/dev/null; then
    echo "暫時的 worktree 刪不掉，手動刪：$base（再跑 git worktree prune）" >&2
  fi
}
owner="$$ $root $(date '+%m-%d %H:%M')"
trap cleanup EXIT
# flutter test 收到 Ctrl+C 會自己正常結束，bash 就不會跟著停；明確結束，不再跑下一輪。
trap 'echo "中斷了" >&2; exit 130' INT TERM

# 鎖是一個資料夾：mkdir 不是成功就是已經存在，兩個 session 不會同時拿到。
# 拿著鎖的程序已經不在（被中斷），或建好資料夾卻沒寫進擁有者就停住超過一分鐘，就接手。
stale() {
  local holder pid
  holder=$(cat "$lock/owner" 2>/dev/null || true)
  pid=${holder%% *}
  if [ -n "$pid" ]; then
    ! kill -0 "$pid" 2>/dev/null
  else
    [ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]
  fi
}
# 接手也要互斥：兩個等待的人同時看到舊鎖失效時，後刪的那個會刪掉先接手那個剛拿到的鎖。
# 拿到 reclaim 的人在裡面重新確認一次才刪；鎖只有 reclaim 的持有者會刪，確認後不會再換手。
reclaim() {
  mkdir "$lock.reclaim" 2>/dev/null || {
    # 持有 reclaim 的程序在這幾毫秒裡被中斷，留下的資料夾一分鐘後清掉。
    [ -n "$(find "$lock.reclaim" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$lock.reclaim" 2>/dev/null
    return 1
  }
  local took=1
  if stale; then
    echo "上一個量測（$(cat "$lock/owner" 2>/dev/null || echo 沒有記下是誰)）已經不在了，接手它的鎖" >&2
    rm -rf "$lock"
    took=0
  fi
  rmdir "$lock.reclaim"
  return $took
}
# checkout hook 與下方複製都會讀目前工作區的 sqlite3 建置快取。
building=1
nr_build_slot "$root"
git worktree add --detach -q "$base" "$base_commit"
# 新 worktree 的 sqlite3 原生函式庫照 AGENTS.md「環境」的做法沿用這裡的快取，不重新下載。
if [ -d .dart_tool/hooks_runner/shared/sqlite3 ]; then
  mkdir -p "$base/.dart_tool/hooks_runner/shared"
  cp -R .dart_tool/hooks_runner/shared/sqlite3 "$base/.dart_tool/hooks_runner/shared/"
fi

others() {
  if command -v tasklist.exe >/dev/null 2>&1; then
    tasklist.exe //FI "IMAGENAME eq flutter_tester.exe" //NH 2>/dev/null | grep -c flutter_tester || true
  else
    pgrep -c flutter_tester 2>/dev/null || true
  fi
}

# 記回收記憶體與 CPU 取樣要連到測試的 VM。
# FRAME_VIEW 的錄影要連 VM 暫停其他 isolate；量數字那次也開，兩次條件一樣。
vm=()
[ "${FRAME_GC:-}" = 1 ] || [ "${FRAME_CPU:-}" = 1 ] || [ "${FRAME_VIEW:-}" = 1 ] && vm=(--enable-vmservice)

run() {
  local side=$1 name=$2 dir=$3 present=() f busy
  for f in "${files[@]}"; do
    [ -f "$dir/$f" ] && present+=("$f")
  done
  if [ ${#present[@]} -eq 0 ]; then
    echo "  $name：沒有這些測試檔，跳過" >&2
    return
  fi
  busy=$(others)
  [ "${busy:-0}" -gt 0 ] && echo "  提醒：電腦上還有 $busy 個 flutter_tester 在跑，這次的數字可能偏高" >&2
  echo "  $name" >&2
  # 摘要在測試的檢查之前印出，沒全過的那次數字可能是沒量完的，不算進表。
  nr_wait_memory
  if ! (cd "$dir" && flutter test -j 1 --run-skipped -t frame_budget ${vm[@]+"${vm[@]}"} "${present[@]}") > "$out/$side.log" 2>&1; then
    mv "$out/$side.log" "$out/failed-$side.log"
    echo "  $name的測試沒有全過，停下來；看 $out/failed-$side.log" >&2
    exit 1
  fi
}

waited=""
while true; do
  if [[ $building == 0 ]]; then
    building=1
    nr_build_slot "$root"
  fi
  if mkdir "$lock" 2>/dev/null; then break; fi
  # 其他工作區計時時，本工作區仍可以快測。
  release_build
  stale && reclaim && continue
  [ -n "$waited" ] || echo "等別的量測結束：$(cat "$lock/owner" 2>/dev/null)" >&2
  waited=1
  sleep 2
done
echo "$owner" > "$lock/owner"

# FRAME_BASE_TESTS=head：改前也跑目前的量測程式與這幾個測試檔，兩邊做的操作一模一樣
# （只改了測試、或測試改成真的按按鈕時用）。改前的 App 沒有測試要按的東西時會失敗。
if [ "${FRAME_BASE_TESTS:-}" = head ]; then
  cp -R test/support/. "$base/test/support/"
  for f in "${files[@]}"; do
    mkdir -p "$base/$(dirname "$f")"
    cp "$f" "$base/$f"
  done
fi
echo "改前 $(git log -1 --format='%h %s' "$base_commit")，改後是目前的工作目錄，各跑 $repeat 次" >&2
# 輪流跑：電腦的狀態隨時間漂移時，兩邊受到的影響差不多。
for ((i = 1; i <= repeat; i++)); do
  suffix=""
  [ "$i" -gt 1 ] && suffix="-$i"
  [ "$repeat" -gt 1 ] && echo "第 $i 次" >&2
  run "base$suffix" 改前 "$base"
  run "head$suffix" 改後 "$root"
done

release_timing
if [[ ${FRAME_VIEW:-} != 1 ]]; then release_build; fi
summarize "$out" | tee "$out/summary.md"

# 錄影：兩邊各跑一次開了 FRAME_RECORD 的同一批測試，再做成並排頁。
view() {
  local rec py side name dir present f win
  if [ -n "${FRAME_VIEW_DIR:-}" ]; then
    rec=$FRAME_VIEW_DIR
  elif [ -d /d ] && command -v cygpath >/dev/null 2>&1; then
    rec=/d/nr-motion
  else
    rec=$out
  fi
  rec="$rec/rec-$(basename "$out")"
  py=$(command -v python || command -v python3)
  for side in base head; do
    if [ $side = base ]; then name=改前; dir=$base; else name=改後; dir=$root; fi
    present=()
    for f in "${files[@]}"; do
      [ -f "$dir/$f" ] && present+=("$f")
    done
    [ ${#present[@]} -gt 0 ] || continue
    if [ ! -f "$dir/test/support/frame_capture.dart" ]; then
      cp "$root/test/support/frame_capture.dart" "$root/test/support/frame_budget.dart" "$dir/test/support/"
    fi
    echo "  $name錄影" >&2
    # 舊版每個測試檔都從 001 編號，各自寫到獨立資料夾。
    for f in "${present[@]}"; do
      win=$(nr_disk_dir "$rec/$side/${f//\//_}")
      command -v cygpath >/dev/null 2>&1 && win=$(cygpath -m "$win")
      nr_wait_memory
      if ! (cd "$dir" && FRAME_RECORD="$win" flutter test -j 1 --run-skipped -t frame_budget --enable-vmservice "$f") >> "$out/record-$side.log" 2>&1; then
        echo "  $name錄影的測試沒有全過，頁面只放錄到的段落；看 $out/record-$side.log" >&2
      fi
    done
  done
  release_build
  "$py" "$root/tool/frame_viewer/compare.py" "$rec/base" "$rec/head" "$out/view.html" "$out/summary.md" >&2
  if [ "${FRAME_VIEW_KEEP:-}" = 1 ]; then
    echo "原始錄影留著（FRAME_VIEW_KEEP=1，看完刪掉）：$rec" >&2
  else
    rm -rf "$rec"
  fi
  local page=$out/view.html
  command -v cygpath >/dev/null 2>&1 && page=$(cygpath -w "$page")
  echo "並排頁：$page" >&2
}
[ "${FRAME_VIEW:-}" = 1 ] && view
echo "完整輸出：$out（看完刪掉）" >&2
