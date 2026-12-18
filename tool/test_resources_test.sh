#!/usr/bin/env bash
# Linux 本機測試排隊、並行數與暫存位置。假 Flutter 不編譯專案。
set -euo pipefail
cd "$(dirname "$0")/.."
source tool/test_resources.sh
work=$(mktemp -d /var/tmp/nr-test-resources.XXXXXXXX)
trap 'rm -rf "$work"' EXIT

nr_available_mib() { cat "$work/available"; }
check_jobs() {
  local expected=$2
  echo "$1" > "$work/available"
  shift 2
  nr_test_args "$@"
  [[ ${nr_args[*]} == "-j $expected test/units" ]]
}
check_jobs 12288 4 test/units
check_jobs 12287 2 test/units --concurrency=12
check_jobs 8192 2 -j8 test/units
check_jobs 8191 1 test/units
check_jobs 4096 1 test/units
check_jobs 17000 3 -j 3 test/units
check_jobs 17000 1 --concurrency 1 test/units
FRAME_RECORD="$work/video" check_jobs 17000 1 test/units
nr_test_args --name polish test/units
[[ ${nr_args[*]} == '-j 4 --name polish test/units' ]]
nr_test_args --run-skipped --tags 'screens || polish'
[[ ${nr_args[*]} == '-j 1 --run-skipped --tags screens || polish' ]]
nr_test_args -x screens --tags screensaver
[[ ${nr_args[1]} == 4 ]]
for target in test/support/frame_budget_test.dart test/features/screensaver_test.dart --name=polish; do
  nr_test_args "$target"
  [[ ${nr_args[1]} == 4 ]]
done
for target in -tscreens test/_screens/a.dart "$PWD/tool/reader_stress/smooth.dart" ./test/screens/a.dart --tags=frame_budget; do
  nr_test_args "$target"
  [[ ${nr_args[1]} == 1 ]]
done
for tag in animation_survey frame_budget reader_stress screens polish; do
  nr_test_args -j 9 "test/$tag"
  [[ ${nr_args[*]} == "-j 1 test/$tag" ]]
done
if nr_test_args --concurrency 0 2>"$work/error"; then exit 1; fi
grep -q '正整數' "$work/error"
echo 'ok   依可用記憶體分級，手動只能降低，錄影與量測單工'

wait_for() {
  for ((i=0; i<200; i++)); do
    if grep -qs "$1" "$2"; then return 0; fi
    sleep 0.05
  done
  echo "等不到 $1" >&2
  return 1
}
check_jobs 4095 1 test/units
(nr_test_args test/screens && echo "${nr_args[*]}") > "$work/resumed" 2>"$work/low" &
waiting=$!
wait_for '等到' "$work/low"
[[ ! -s $work/resumed ]]
echo 16000 > "$work/available"
wait "$waiting"
grep -qx -- '-j 1 test/screens' "$work/resumed"
echo 'ok   低記憶體下快測仍可執行，重測等待恢復'

export HOME="$work/home" PATH="$work/bin:$PATH" TMPDIR=/dev/shm
mkdir -p "$work"/{bin,home,a/tool,b/tool}
for copy in a b; do
  cp tool/{flutter_test,test_resources}.sh "$work/$copy/tool/"
done
cat > "$work/bin/flutter" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $(stat -f -c %T "$TMPDIR") != tmpfs ]]
echo "$*" > started
case "$*" in
  *test/a) exec sleep 30 ;;
  *test/b) echo '驗證錯誤輸出' >&2; exit 17 ;;
esac
EOF
chmod +x "$work/bin/flutter"
(cd "$work/a" && exec bash tool/flutter_test.sh test/a) &
first=$!
wait_for 'test/a' "$work/a/started"
(cd "$work/b" && FLUTTER_TEST_WALL=1s exec bash tool/flutter_test.sh test/b) >"$work/b.log" 2>&1 &
second=$!
wait_for 'test/b' "$work/b/started"
kill -0 "$first"
(cd "$work/a" && FLUTTER_TEST_WALL=1s exec bash tool/flutter_test.sh test/next) >"$work/next.log" 2>&1 &
next=$!
wait_for '等前一批' "$work/next.log"
sleep 1.1
grep -q 'test/a' "$work/a/started"
kill -TERM "$first"
wait "$first" && exit 1
wait "$next"
grep -q 'test/next' "$work/a/started"
status=0
wait "$second" || status=$?
[[ $status == 17 ]]
wait_for '驗證錯誤輸出' "$work/b.log"
grep -q 'test/b' "$work/b/started"
echo 'ok   跨工作區並行，同工作區排隊不計時，取消後接手，錯誤輸出與結束碼保留'

ln -s /dev/shm "$work/memory"
if nr_disk_dir "$work/memory" > /dev/null 2>"$work/error"; then exit 1; fi
grep -q '需要硬碟' "$work/error"
if FRAME_RECORD="$work/memory" bash tool/flutter_test.sh test/units 2>"$work/error"; then exit 1; fi
grep -q '需要硬碟' "$work/error"
if NR_SURVEY_ROOT="$work/memory" bash tool/animation_survey/run_all.sh tabs 2>"$work/error"; then exit 1; fi
grep -q '需要硬碟' "$work/error"
if FRAME_VIEW=1 FRAME_VIEW_DIR="$work/memory" bash tool/frame_budget_compare.sh HEAD test/frame_budget/tab_switch_frame_budget_test.dart 2>"$work/error"; then exit 1; fi
grep -q '需要硬碟' "$work/error"
echo 'ok   錄影路徑透過連結指向記憶體時也會拒絕'

# 在隔離的副本走非 Linux 的工作區鎖，不碰實際工作區。
mkdir -p "$work/local"/{tool,.dart_tool/flutter_test.lock}
cp tool/{flutter_test,test_resources}.sh "$work/local/tool/"
mkdir -p "$work/local/tool/animation_survey"
cp tool/animation_survey/run_all.sh "$work/local/tool/animation_survey/"
cd "$work/local"
export TMPDIR="$work"
lock=.dart_tool/flutter_test.lock
local_test() {
  timeout 8s bash -c 'OSTYPE=msys; source "$0" test/local' tool/flutter_test.sh
}
local_test
grep -q 'test/local' started
[[ ! -e $lock ]]
echo 'ok   上次中斷留下的空鎖可接手'

mkdir "$lock"
echo "$$" > "$lock/pid"
local_test >"$work/local.log" 2>&1 &
waiter=$!
wait_for '等它跑完' "$work/local.log"
[[ $(cat "$lock/pid") == "$$" ]]
rm "$lock/pid"
rmdir "$lock"
wait "$waiter"
echo 'ok   活著的持有人不會被清掉'

mkdir "$lock"
local_test >"$work/startup.log" 2>&1 &
waiter=$!
wait_for '等它跑完' "$work/startup.log"
echo "$$" > "$lock/pid"
sleep 2.2
[[ $(cat "$lock/pid") == "$$" ]]
echo 99999999 > "$lock/pid"
wait "$waiter"
[[ ! -e $lock ]]
echo 'ok   剛建好目錄才寫入的持有人仍受保護，失效 pid 可接手'

# 快測尚未放行時，動畫巡檢不能進入 Flutter。結束後不得留下鎖。
echo 'import sys; sys.exit(0)' > tool/animation_survey/make_pages.py
mkdir "$lock"
echo "$$" > "$lock/pid"
NR_SURVEY_ROOT="$work" timeout 10s bash -c 'OSTYPE=msys; source "$0" --metrics tabs' \
  tool/animation_survey/run_all.sh >"$work/survey.log" 2>&1 &
waiter=$!
wait_for '等它跑完' "$work/survey.log"
[[ $(cat "$lock/pid") == "$$" ]]
grep -q 'test/local' started
rm "$lock/pid"
rmdir "$lock"
wait "$waiter"
grep -q 'tabs_survey_test.dart' started
[[ ! -e $lock ]]
echo 'ok   非 Linux 巡檢與快測共用工作區鎖，完成後釋放'
