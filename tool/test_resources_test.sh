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
NR_SURVEY_ROOT="$work/survey" check_jobs 17000 1 test/units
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
  *test/slow) echo '00:00 +0: 還在執行'; exec sleep 30 ;;
  *test/unlimited) sleep 1; echo '00:01 +1: All tests passed!' ;;
  *test/result) echo '00:01 +1: All tests passed!' ;;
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
grep -q '驗證錯誤輸出' "$work/b.log"
grep -q 'test/b' "$work/b/started"
echo 'ok   跨工作區並行，同工作區排隊不計時，取消後接手，錯誤輸出與結束碼保留'

# 外部套件的編譯快取：各工作區共用一份，不含工作區內的套件，編不成照樣測試。
export XDG_CACHE_HOME="$work/cache"
shared=$XDG_CACHE_HOME/night-reader-test
mkdir -p "$work/bin/cache"
touch "$work/bin/cache/flutter_tools.stamp"
mv "$work/bin/flutter" "$work/flutter"
cat > "$work/bin/flutter" <<'EOF'
#!/usr/bin/env bash
set -eu
echo "$*" >> started
if [[ $* == *seed_test.dart ]]; then
  cp "${*: -1}" seed.dart
  if [[ -e seed-fails ]]; then exit 1; fi
  if [[ -e seed-hangs ]]; then exec sleep 30; fi
  mkdir -p build/test_cache/build
  echo external > build/test_cache/build/key.dill
fi
EOF
chmod +x "$work/bin/flutter"
seed_project() {
  mkdir -p "$work/$1"/{tool,lib,test,.dart_tool}
  cp tool/{flutter_test,test_resources}.sh "$work/$1/tool/"
  echo "name: app" > "$work/$1/pubspec.yaml"
  echo "$2" > "$work/$1/pubspec.lock"
  cat > "$work/$1/.dart_tool/package_config.json" <<'EOF'
{"packages": [
  {
    "name": "app",
    "rootUri": "../"
  },
  {
    "name": "patched",
    "rootUri": "../third_party/patched"
  },
  {
    "name": "wrapper",
    "rootUri": "file:///cache/wrapper"
  },
  {
    "name": "outside",
    "rootUri": "file:///cache/outside"
  }
]}
EOF
  cat > "$work/$1/.dart_tool/package_graph.json" <<'EOF'
{"packages": [
    {
      "name": "app",
      "dependencies": [
        "wrapper",
        "outside"
      ],
      "devDependencies": []
    },
    {
      "name": "wrapper",
      "dependencies": [
        "patched"
      ]
    },
    {
      "name": "patched",
      "dependencies": []
    },
    {
      "name": "outside",
      "dependencies": []
    }
]}
EOF
  printf "import 'package:%s';\n" app/a.dart patched/a.dart wrapper/a.dart outside/a.dart > "$work/$1/lib/a.dart"
  git -C "$work/$1" init -q
  git -C "$work/$1" add lib pubspec.yaml
}
seed_run() { (cd "$work/$1" && bash tool/flutter_test.sh test/result) >"$work/seed.log" 2>&1; }
seeds() { find "$shared" -name '*.dill' 2>/dev/null | wc -l; }
nr_available_mib_real=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
if (( nr_available_mib_real < 8192 )); then
  echo '略過 編譯快取：可用記憶體不到 8 GiB，工具本身也不會編'
else
  for copy in first second untracked changed failed hung; do seed_project $copy one; done
  git -C "$work/untracked" rm -rq --cached .
  seed_run untracked
  if grep -q seed_test "$work/untracked/started" || [[ $(seeds) != 0 ]]; then exit 1; fi
  echo 'ok   沒有 Git 紀錄的執行副本不編共用快取，不留下空的給別人用'

  seed_run first
  [[ $(grep -c seed_test "$work/first/started") == 1 && $(seeds) == 1 ]]
  grep -q 'package:outside/a.dart' "$work/first/seed.dart"
  if grep -qE 'package:(app|patched|wrapper)/' "$work/first/seed.dart"; then exit 1; fi
  seed_run second
  if grep -q seed_test "$work/second/started"; then exit 1; fi
  grep -qx external "$work/second/build/test_cache/build/key.dill"
  echo own > "$work/second/build/test_cache/build/key.dill"
  seed_run second
  grep -qx own "$work/second/build/test_cache/build/key.dill"
  seed_run untracked
  grep -qx external "$work/untracked/build/test_cache/build/key.dill"
  echo 'ok   新工作區沿用共用的編譯快取，不含工作區內的套件，已有的不覆蓋'

  echo two > "$work/changed/pubspec.lock"
  seed_run changed
  [[ $(seeds) == 2 ]]
  echo three > "$work/failed/pubspec.lock"
  touch "$work/failed/seed-fails"
  seed_run failed
  seed_run failed
  [[ $(grep -c seed_test "$work/failed/started") == 1 && $(grep -c test/result "$work/failed/started") == 2 ]]
  [[ $(seeds) == 2 ]]
  echo 'ok   套件換版另外編，編不成只試一次並照樣測試'

  echo four > "$work/hung/pubspec.lock"
  touch "$work/hung/seed-hangs"
  (cd "$work/hung" && exec bash tool/flutter_test.sh test/result) >/dev/null 2>&1 &
  hung=$!
  wait_for seed_test "$work/hung/started"
  kill -TERM "$hung"
  status=0
  wait "$hung" || status=$?
  [[ $status == 143 ]]
  if grep -q test/result "$work/hung/started"; then exit 1; fi
  flock -w 1 "$work/hung/.dart_tool/flutter-test.lock" true
  flock -w 1 "$shared/lock" true
  [[ $(seeds) == 2 ]]
  echo 'ok   編譯快取時取消，會停掉編譯並讓出工作區'
fi
mv "$work/flutter" "$work/bin/flutter"
rm "$work/bin/cache/flutter_tools.stamp"

# 只干預測試輸出，不影響估算記憶體。過濾完以前不能交出成功結果。
NR_AWK=$(command -v awk)
export NR_AWK
cat > "$work/bin/awk" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == -v && $2 == wall=* ]]; then
  case ${NR_FILTER:-} in
    delayed) sleep 0.3 ;;
    fail) cat >/dev/null; exit 18 ;;
  esac
fi
exec "$NR_AWK" "$@"
EOF
chmod +x "$work/bin/awk"
(cd "$work/b" && NR_FILTER=delayed bash tool/flutter_test.sh test/result) > "$work/result.log"
grep -qx '00:01 +1: All tests passed!' "$work/result.log"
status=0
(cd "$work/b" && NR_FILTER=fail bash tool/flutter_test.sh test/result) || status=$?
[[ $status == 18 ]]
if (cd "$work/b" && bash tool/flutter_test.sh test/result) >/dev/full 2>"$work/full.log"; then
  echo '日誌無法寫入卻回報成功' >&2
  exit 1
fi
status=0
(cd "$work/b" && FLUTTER_TEST_WALL=0.3s bash tool/flutter_test.sh test/slow) >"$work/timeout.log" || status=$?
[[ $status == 124 ]]
grep -q '最後在跑' "$work/timeout.log"
grep -q '還在執行' "$work/timeout.log"
echo 'ok   回報前寫完輸出，日誌失敗與測試逾時都不當成成功'

# 驗證工具會整組停掉工作，不能留下仍在寫建置目錄的子程序。
(cd "$work/b" && FLUTTER_TEST_WALL=3s exec setsid bash tool/flutter_test.sh test/a) &
batch=$!
wait_for 'test/a' "$work/b/started"
kill -KILL -- "-$batch"
wait "$batch" 2>/dev/null && exit 1
flock -w 1 "$work/b/.dart_tool/flutter-test.lock" true
echo 'ok   強制取消整批測試後，下一批能立即取得工作區'

(cd "$work/b" && FLUTTER_TEST_WALL=0 exec bash tool/flutter_test.sh test/unlimited) >"$work/unlimited.log" 2>&1 &
unlimited=$!
wait_for 'test/unlimited' "$work/b/started"
kill -TERM "$unlimited"
if wait "$unlimited"; then
  echo '不限時間時取消測試卻回報成功' >&2
  exit 1
fi
if grep -q 'All tests passed!' "$work/unlimited.log"; then exit 1; fi
echo 'ok   不限時間時也會傳遞取消訊號'

ln -s /dev/shm "$work/memory"
if nr_disk_dir "$work/memory" > /dev/null 2>"$work/error"; then exit 1; fi
grep -q '需要硬碟' "$work/error"
echo 'ok   巡檢資料夾透過連結指向記憶體時也會拒絕'

# 在隔離的副本走非 Linux 的工作區鎖，不碰實際工作區。
mkdir -p "$work/local"/{tool,.dart_tool/flutter_test.lock}
cp tool/{flutter_test,test_resources}.sh "$work/local/tool/"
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
