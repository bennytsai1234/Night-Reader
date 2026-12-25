#!/usr/bin/env bash
# 由本機測試入口載入。同一工作區共用建置產物，每次啟動 Flutter 前重看記憶體。
nr_disk_dir() {
  local path=$1 fs
  mkdir -p -- "$path" || return 1
  if [[ $OSTYPE == linux* ]]; then
    fs=$(stat -f -c %T -- "$path") || return 1
    case $fs in
      tmpfs|ramfs) echo "夜讀測試需要硬碟，請更換輸出資料夾：$path（$fs）" >&2; return 1 ;;
    esac
  fi
  (cd -- "$path" && pwd -P)
}

nr_test_slot() {
  nr_test_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || return 1
  nr_build_slot "$nr_test_root" || return 1
  if [[ $OSTYPE != linux* ]]; then
    trap 'nr_release_build_slot "$nr_test_root"' EXIT
  fi
  nr_test_storage
}

nr_build_slot() {
  if [[ $OSTYPE != linux* ]]; then
    nr_directory_slot "$1/.dart_tool/flutter_test.lock" >&2
    return
  fi
  # 同一份 Flutter 建置產物不能同時寫入。
  local dir=$1/.dart_tool
  mkdir -p "$dir" || return 1
  exec 9>>"$dir/flutter-test.lock" || return 1
  if ! flock -n 9; then
    echo '這個工作區已有測試在跑，等前一批結束。' >&2
    flock 9 || return 1
  fi
}

nr_release_build_slot() {
  if [[ $OSTYPE == linux* ]]; then
    exec 9>&-
  else
    nr_release_directory_slot "$1/.dart_tool/flutter_test.lock"
  fi
}

nr_test_storage() {
  [[ $OSTYPE == linux* ]] || return 0
  local tmp=${TMPDIR:-/var/tmp}
  case $(stat -f -c %T -- "$tmp" 2>/dev/null) in
    ''|tmpfs|ramfs) tmp=/var/tmp ;;
  esac
  TMPDIR=$(nr_disk_dir "$tmp") || return 1
  export TMPDIR
}

nr_available_mib() {
  awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo
}

nr_wait_memory() {
  [[ $OSTYPE == linux* ]] || return 0
  local available waiting=
  while true; do
    available=$(nr_available_mib) || return 1
    if [[ ! $available =~ ^[0-9]+$ ]]; then
      echo '讀不到可用記憶體，無法開始測試。' >&2
      return 1
    fi
    if (( available >= 4096 )) || [[ ${1:-} == ordinary ]]; then
      if (( available >= 12288 )); then nr_jobs=4
      elif (( available >= 8192 )); then nr_jobs=2
      else nr_jobs=1
      fi
      return 0
    fi
    if [[ -z $waiting ]]; then
      echo "可用記憶體只剩 $available MiB，等到 4 GiB 再開始夜讀測試。" >&2
      waiting=1
    fi
    sleep 2
  done
}

# 新工作區第一次測試，時間大多花在編譯外部套件。編好只含外部套件的快取，讓同一台
# 電腦的工作區共用。編譯器載入快取時會逐檔比對內容，並核對 SDK 與套件位置，不合的
# 就重編，拿到舊的只會變慢。不能放專案與 third_party 的程式：路徑隨工作區不同，
# 混進一個，編譯器在別的工作區就整份不用。
nr_seed_compile_cache() {
  [[ $OSTYPE == linux* ]] || return 0
  local root=$nr_test_root cache=$nr_test_root/build/test_cache/build
  local flutter stamp key shared seed name dill
  [[ -f $root/pubspec.yaml && -f $root/pubspec.lock ]] || return 0
  flutter=$(readlink -f "$(command -v flutter)") || return 0
  stamp=${flutter%/*}/cache/flutter_tools.stamp
  [[ -f $stamp ]] || return 0
  key=$({ echo "$flutter"; cat "$stamp" "$root/pubspec.yaml" "$root/pubspec.lock"; } | sha256sum) || return 0
  shared=${XDG_CACHE_HOME:-$HOME/.cache}/night-reader-test
  seed=$shared/${key%% *}
  if ! compgen -G "$seed/*.dill" >/dev/null; then
    # 已經有快取的工作區用自己的，不為它另外編一份。
    if compgen -G "$cache/*.dill" >/dev/null || [[ -e $seed/failed ]]; then return 0; fi
    # 要編哪些套件照 Git 追蹤的檔案找。沒有 Git 紀錄的執行副本找不到，會留下一份空的
    # 給所有工作區用，所以只沿用、不編。
    git -C "$root" ls-files --error-unmatch pubspec.yaml >/dev/null 2>&1 || return 0
    nr_build_seed || return $?
  fi
  for dill in "$seed"/*.dill; do
    name=${dill##*/}
    if [[ ! -f $dill || -e $cache/$name ]]; then continue; fi
    mkdir -p "$cache" && cp --reflink=auto "$dill" "$cache/$name.new" &&
      mv "$cache/$name.new" "$cache/$name" || rm -f "$cache/$name.new"
    touch "$seed"
  done
  return 0
}

# 沿用 nr_seed_compile_cache 的變數。編不成不影響測試，只有取消才往外傳。
nr_build_seed() {
  local work=$root/.dart_tool/test_seed available lock status=0 pid
  available=$(nr_available_mib)
  [[ $available =~ ^[0-9]+$ ]] && (( available >= 8192 )) || return 0
  mkdir -p "$shared" "$work" || return 0
  exec {lock}>>"$shared/lock" || return 0
  # 別的工作區正在編同一份時不等，這次照原本的方式從頭編。
  if ! flock -n "$lock"; then exec {lock}>&-; return 0; fi
  echo '這個套件版本第一次測試，先編好外部套件給各工作區共用，約半分鐘。' >&2
  # 取消時連同編譯一起停，不留下還在寫建置目錄的程序。
  trap 'kill "$pid" 2>/dev/null; wait "$pid"; exit 143' TERM INT
  (
    trap - TERM INT
    exec {lock}>&-
    cd "$root" || exit 1
    if [[ ! .dart_tool/package_graph.json -nt pubspec.lock ]]; then
      timeout 2m flutter pub get --offline --enforce-lockfile || exit 124
    fi
    nr_seed_test > "$work/seed_test.dart" || exit 1
    exec timeout -k 10s 5m flutter test --no-pub "$work/seed_test.dart"
  ) >"$work/log" 2>&1 &
  pid=$!
  wait "$pid" || status=$?
  trap - TERM INT
  if (( status == 0 )); then
    mkdir -p "$seed"
    for dill in "$cache"/*.dill; do
      cp --reflink=auto "$dill" "$seed/new" && mv "$seed/new" "$seed/${dill##*/}" || rm -f "$seed/new"
    done
    # 每份一百多 MB，只留最近用過的三份。
    ls -1dt "$shared"/*/ | tail -n +4 | while IFS= read -r dill; do rm -rf "$dill"; done
  elif (( status != 124 && status < 128 )); then
    # 編不過的內容重試也一樣，等套件或 Flutter 換版再編。
    mkdir -p "$seed" && cp "$work/log" "$seed/failed"
  fi
  exec {lock}>&-
}

# 印出匯入所有外部套件的測試檔。直接或間接用到工作區內套件的不算外部。
nr_seed_test() {
  local own
  own=$(awk '
    FNR == 1 { part++ }
    /"name":/ { split($0, a, "\""); name = a[4]; next }
    part == 1 && /"rootUri": "\.\.?\// { own[name] = 1 }
    part == 2 && /ependencies": \[/ { reading = /"dependencies": \[$/; next }
    part == 2 && /\]/ { reading = 0 }
    part == 2 && reading { split($0, a, "\""); user[++n] = name; used[n] = a[2] }
    END {
      do {
        more = 0
        for (i = 1; i <= n; i++) if (used[i] in own && !(user[i] in own)) { own[user[i]] = 1; more = 1 }
      } while (more)
      for (name in own) printf "%s ", name
    }
  ' .dart_tool/package_config.json .dart_tool/package_graph.json) || return 1
  [[ $own ]] || return 1
  git grep -hoE "^(import|export) 'package:[^']+'" -- lib test | awk -F"[:/']" -v own="$own" '
    BEGIN { split(own, a, " "); for (i in a) skip[a[i]] = 1; skip["flutter_test"] = 1 }
    !($3 in skip) { sub(/^export/, "import"); if (!seen[$0]++) print $0 ";" }
  '
  echo "import 'package:flutter_test/flutter_test.dart' as t;"
  echo "void main() => t.test('seed', () {});"
}

# 允許呼叫端少開，合併成一個 -j，避免後面的參數蓋掉上限。
nr_test_args() {
  local workload=ordinary
  local requested arg tags limit=4
  nr_args=()
  if [[ -n ${NR_SURVEY_ROOT:-} || ${FRAME_GC:-} == 1 ||
        ${FRAME_CPU:-} == 1 || -n ${FRAME_ATTRIBUTE:-} ]]; then
    workload=heavy
  fi
  while (( $# )); do
    arg=$1
    shift
    case $arg in
      -j|--concurrency) requested=${1:-}; if (( $# )); then shift; fi ;;
      -j?*) requested=${arg#-j} ;;
      --concurrency=*) requested=${arg#*=} ;;
      -n|--name|-N|--plain-name|-x|--exclude-tags)
        nr_args+=("$arg")
        if (( $# )); then nr_args+=("$1"); shift; fi
        continue ;;
      -t|--tags|-t?*|--tags=*)
        nr_args+=("$arg")
        case $arg in
          -t|--tags)
            tags=${1:-}
            if (( $# )); then nr_args+=("$1"); shift; fi ;;
          --tags=*) tags=${arg#*=} ;;
          *) tags=${arg#-t} ;;
        esac
        if [[ $tags =~ (^|[^[:alnum:]_-])(animation_survey|frame_budget|reader_stress|screens|polish)($|[^[:alnum:]_-]) ]]; then
          workload=heavy
        fi
        continue ;;
      -*) nr_args+=("$arg"); continue ;;
      *)
        # 只認完整目錄，避免 frame_budget_test.dart 等單元測試被限速。
        case "/$arg/" in
          */animation_survey/*|*/frame_budget/*|*/reader_stress/*|*/screens/*|*/_screens/*|*/polish/*)
            workload=heavy ;;
        esac
        nr_args+=("$arg")
        continue ;;
    esac
    if [[ ! $requested =~ ^[1-9][0-9]*$ ]]; then
      echo '測試並行數必須是正整數。' >&2
      return 2
    fi
    if [[ $requested == [1-3] ]] && (( requested < limit )); then limit=$requested; fi
  done
  nr_wait_memory "$workload" || return 1
  if [[ $workload == heavy ]]; then nr_jobs=1; fi
  if (( limit < nr_jobs )); then nr_jobs=$limit; fi
  nr_args=(-j "$nr_jobs" "${nr_args[@]}")
}

# 沒有 flock 的平台使用工作區鎖。mkdir 到登記 pid 之間可能被中止。
# 只有成功獨佔建立 pid 的程序能開跑。rmdir 只會移除仍然空的目錄。
nr_directory_slot() {
  local lock=$1 owner waiting='' empty=''
  mkdir -p "$(dirname "$lock")" || return 1
  while true; do
    if mkdir "$lock" 2>/dev/null; then
      if (set -C; echo "$$" > "$lock/pid") 2>/dev/null; then return 0; fi
    fi
    owner=$(cat "$lock/pid" 2>/dev/null) || owner=
    if [[ -z $owner ]]; then
      if [[ $empty ]] && rmdir "$lock" 2>/dev/null; then continue; fi
      empty=1
    else
      empty=
      # 同一個舊 pid 只由一位等待者清理。取得資格後再讀一次，避免刪到新主人。
      if [[ $owner =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$owner" 2>/dev/null &&
          mkdir "$lock/reap-$owner" 2>/dev/null; then
        if [[ $(cat "$lock/pid" 2>/dev/null) == "$owner" ]] && ! kill -0 "$owner" 2>/dev/null; then
          rm "$lock/pid" || return 1
        fi
        rmdir "$lock/reap-$owner" || return 1
        rmdir "$lock" 2>/dev/null || true
        continue
      fi
    fi
    if [[ ! $waiting ]]; then
      echo "flutter_test.sh: 這個資料夾已有另一個 flutter test 在跑，等它跑完再開始…"
      waiting=1
    fi
    sleep 2
  done
}

nr_release_directory_slot() {
  local lock=$1
  if [[ $(cat "$lock/pid" 2>/dev/null) == "$$" ]]; then
    rm "$lock/pid" && { rmdir "$lock" 2>/dev/null || true; }
  fi
}
