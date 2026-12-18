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
  if [[ -n ${FRAME_RECORD:-} ]]; then
    FRAME_RECORD=$(nr_disk_dir "$FRAME_RECORD") || return 1
    export FRAME_RECORD
  fi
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

# 允許呼叫端少開，合併成一個 -j，避免後面的參數蓋掉上限。
nr_test_args() {
  local workload=ordinary
  local requested arg tags limit=4
  nr_args=()
  if [[ -n ${FRAME_RECORD:-} || -n ${NR_SURVEY_ROOT:-} || ${FRAME_GC:-} == 1 ||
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
