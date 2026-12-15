#!/usr/bin/env bash
# 閱讀器離線壓力測試。預設七組。回收診斷另用 gc 或 continuous。
set -euo pipefail
cd "$(dirname "$0")/../.."
all=(fixed close ctrl edge light dark soak)
if (( $# == 0 )); then set -- all; fi
if [[ "$1" == all && $# == 1 ]]; then set -- "${all[@]}"; fi
for group in "$@"; do
  case "$group" in
    fixed|close|ctrl|edge|light|dark|soak|gc|continuous) ;;
    *) echo "用法：tool/reader_stress/run.sh [all | fixed close ctrl edge light dark soak gc continuous]" >&2; exit 2 ;;
  esac
done

out=".local/reader-stress/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$out"
echo "結果寫入 $out"
printf 'group\tseconds\tstatus\n' > "$out/times.tsv"
total=$SECONDS
failed=0
for group in "$@"; do
  mode=$group
  target=scroll
  flags=()
  frame_gc=0
  case "$group" in
    close|ctrl) target=reopen ;;
    gc|continuous) target=latency; frame_gc=1; flags+=(--enable-vmservice) ;;
    light) mode=pixels ;;
    dark) mode=pixels; flags+=(--dart-define=DARK=true) ;;
  esac
  echo "執行 $group"
  start=$SECONDS
  status=0
  FRAME_GC=$frame_gc bash tool/flutter_test.sh --no-pub "tool/reader_stress/$target.dart" \
    "--dart-define=READER_STRESS=$mode" "--dart-define=STRESS_OUTPUT=$out" \
    "${flags[@]}" > "$out/$group.log" 2>&1 || status=$?
  elapsed=$((SECONDS-start))
  printf '%s\t%s\t%s\n' "$group" "$elapsed" "$status" >> "$out/times.tsv"
  if (( status )); then
    cat "$out/$group.log"
    echo "$group 失敗，耗時 $elapsed 秒" >&2
    failed=1
  else
    grep -E 'All tests passed!|^SOAK DONE |^EXIT SUMMARY |^GC |^PIXELS ' "$out/$group.log" || true
    echo "$group 通過，耗時 $elapsed 秒"
  fi
done
echo "總共 $((SECONDS-total)) 秒，逐組耗時見 $out/times.tsv"
exit "$failed"
