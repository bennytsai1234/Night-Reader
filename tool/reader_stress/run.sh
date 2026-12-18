#!/usr/bin/env bash
# 閱讀器離線壓力測試。預設七組。回收診斷另用 gc 或 continuous。
set -euo pipefail
cd "$(dirname "$0")/../.."
# quality 另跑淺深色逐幀重播和同一版本錄好的 Android 快滑追蹤。
# ideal 驗收快滑：長段落淺色一組（ideal-long-light，每段約 400 字）先跑一輪，再照它每步
# 停到的位置停穩重拍成理想畫面逐步對照。另可指定 ideal-light、ideal-dark、ideal-long-dark。
# fling 驗收真手手勢：120 Hz 觸控的抖動、按住、慢拖、中速、按住微捲、加速甩出與放手後的慣性，
# 逐幀對照獨立算出的位置與理想畫面（長段落淺色）。
# BEFORE=<改前輸出目錄> 時再套「不可比改前差」的規則。QUALITY_STEP、QUALITY_FAST 調急捲段
# 每幀位移與幀數，READER_FIXED_LAYOUT_COST 調每字的固定排版成本（微秒）。
# SEED=45017 RUNS=1 FLUTTER_TEST_WALL=5m bash tool/reader_stress/run.sh fuzz smooth
# REPLAY_STEPS=font,scale 單跑 fuzz 的指定步驟，READER_SCALE=3 改起始像素倍率。
traces=
if [[ $# == 1 && $1 == visual ]]; then
  set -- quality-light quality-dark
elif [[ $# == 1 && $1 == ideal ]]; then
  set -- ideal-long-light
elif [[ ${1:-} == quality ]]; then
  if [[ $# != 2 || ! -d "$2" ]]; then
    echo '用法：tool/reader_stress/run.sh quality <包含向前及往返各三輪的追蹤目錄>' >&2
    exit 2
  fi
  traces=$2
  set -- quality-light quality-dark
fi
all=(fixed close ctrl edge light dark soak)
if (( $# == 0 )); then set -- all; fi
if [[ "$1" == all && $# == 1 ]]; then set -- "${all[@]}"; fi
for group in "$@"; do
  case "$group" in
    fixed|close|ctrl|edge|light|dark|soak|gc|continuous|return|quality-light|quality-dark|ideal-light|ideal-dark|ideal-long-light|ideal-long-dark|fling|bombard|fuzz|rhythm|smooth) ;;
    *) echo "用法：tool/reader_stress/run.sh [all | fixed close ctrl edge light dark soak gc continuous return | visual | ideal | ideal-light ideal-dark ideal-long-light ideal-long-dark | fling | bombard | fuzz | rhythm | smooth | quality <追蹤目錄>]" >&2; exit 2 ;;
  esac
done

out=".local/reader-stress/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$out"
cost=${READER_FIXED_LAYOUT_COST:-2}
[[ $cost =~ ^[1-9][0-9]*$ ]] || { echo '排版成本必須是正整數' >&2; exit 2; }
base=$(python3 -I tool/reader_stress/environment.py "$out/environment.json")
echo "結果寫入 $out"
printf 'group\tseconds\tstatus\n' > "$out/times.tsv"
total=$SECONDS
failed=0
for group in "$@"; do
  mode=$group
  target=scroll
  flags=("--dart-define=READER_FIXED_LAYOUT_COST=$cost"
    "--dart-define=STRESS_SCALE=${READER_SCALE:-2.625}")
  frame_gc=0
  case "$group" in
    fuzz|rhythm|smooth)
      target=$group
      if [[ $group == rhythm ]]; then target=smooth; fi
      if [[ ! ${SEED:-45017} =~ ^(0|[1-9][0-9]*)$ || ! ${RUNS:-1} =~ ^[1-9][0-9]*$ ]]; then
        echo '種子須為非負整數，種子數須為正整數。' >&2
        exit 2
      fi
      flags+=(--timeout=5m --dart-define=LONG_PARAGRAPHS=true
        "--dart-define=SEED=${SEED:-45017}" "--dart-define=RUNS=${RUNS:-1}"
        "--dart-define=REPLAY_STEPS=${REPLAY_STEPS:-}")
      ;;
    bombard)
      target=bombard
      flags+=(--timeout=10m --dart-define=LONG_PARAGRAPHS=true)
      ;;
    close|ctrl) target=reopen ;;
    return) target=return_scroll; flags+=(--enable-vmservice) ;;
    gc|continuous) target=latency; frame_gc=1; flags=(--enable-vmservice) ;;
    light) mode=pixels ;;
    dark) mode=pixels; flags+=(--dart-define=DARK=true) ;;
    quality-light|quality-dark|ideal-light|ideal-dark|ideal-long-light|ideal-long-dark)
      target=quality
      if [[ $group == ideal-long-* ]]; then flags+=(--dart-define=LONG_PARAGRAPHS=true); fi
      # 排版時間用固定成本，同一版本每次重播相同；預設每字 2 微秒，同排版成本估算的初值。
      if [[ $group == *-dark ]]; then flags+=(--dart-define=DARK=true); fi
      step=${QUALITY_STEP:-}
      fast=${QUALITY_FAST:-}
      # 驗收加超出預排範圍的急捲：每幀 1500 邏輯像素（2.5 個畫面）、24 幀，從第 3 章起捲。
      if [[ $group == ideal-* ]]; then
        step=${step:-1500}; fast=${fast:-24}; flags+=(--dart-define=QUALITY_START=3)
        # 單一主題調查不跑另一次切換淺深色的回歸測試。
        if [[ ${READER_LIGHT_ONLY:-} == 1 ]]; then flags+=('--name=[取抽]樣'); fi
      fi
      if [[ -n $step ]]; then flags+=("--dart-define=QUALITY_STEP=$step"); fi
      if [[ -n $fast ]]; then flags+=("--dart-define=QUALITY_FAST=$fast"); fi
      ;;
    fling)
      target=fling
      # 理想輪沿用 quality.dart 的書，要和 fling.dart 一樣從第 3 章起。
      flags+=(--dart-define=LONG_PARAGRAPHS=true --dart-define=QUALITY_START=3)
      ;;
  esac
  echo "執行 $group"
  start=$SECONDS
  status=0
  dest=$out
  if [[ $target == quality || $target == fling || $target == bombard || $target == smooth ]]; then dest="$out/$group"; fi
  font=system
  layout=$cost
  if [[ $target == latency ]]; then layout=live; fi
  case $group in fixed|edge|soak|return|close|ctrl) font=flutter-test ;; esac
  if [[ $font == system ]]; then flags+=("--dart-define=STRESS_MANIFEST=$out/environment.json"); fi
  FRAME_GC=$frame_gc FLUTTER_TEST_WALL=${FLUTTER_TEST_WALL:-20m} bash tool/flutter_test.sh --no-pub "tool/reader_stress/$target.dart" \
    "--dart-define=READER_STRESS=$mode" "--dart-define=STRESS_OUTPUT=$dest" \
    "${flags[@]}" > "$out/$group.log" 2>&1 || status=$?
  if [[ $group == ideal-* || $group == fling ]] && (( ! status )); then
    FRAME_GC=0 bash tool/flutter_test.sh --no-pub "tool/reader_stress/$target.dart" \
      "--dart-define=STRESS_OUTPUT=$dest-ideal" --dart-define=IDEAL=true "--dart-define=REPLAY=$dest" \
      "${flags[@]}" > "$out/$group-ideal.log" 2>&1 || status=$?
  fi
  if [[ $target == smooth ]] && (( ! status )); then
    python3 -I -X utf8 tool/reader_stress/smooth.py "$dest" "$group" > "$dest.json" || status=$?
    echo "$group 判讀 $dest.json"
  elif [[ $target == bombard ]] && (( ! status )); then
    python3 -I -X utf8 tool/reader_stress/bombard.py "$dest" > "$dest.json" || status=$?
    echo "調查記錄 $dest.json"
  elif [[ $target == quality || $target == fling ]]; then
    if (( status )); then
      cat "$out/$group.log" "$out/$group-ideal.log" 2>/dev/null || true
      status=2
    elif [[ $group == ideal-* || $group == fling ]]; then
      before=()
      if [[ -n ${BEFORE:-} ]]; then before=(--before "$BEFORE/$group.json"); fi
      python3 -I -X utf8 "tool/reader_stress/$target.py" "$dest" --ideal "$dest-ideal" "${before[@]}" \
        > "$dest.json" || status=$?
      echo "對照理想畫面 $dest.json"
    else
      python3 tool/reader_stress/quality.py "$dest" > "$dest.json" || status=$?
      echo "逐幀結果 $dest.json"
    fi
  fi
  fingerprint=$base
  if [[ $font == system ]]; then
    fingerprint=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("fingerprint", ""))' "$out/environment.json")
    if [[ -z $fingerprint ]]; then echo "缺少載入後的字型記錄" >&2; status=2; fi
  fi
  printf '%s\t%s\t%s\t%s\n' "$group" "$layout" "$font" "$fingerprint" >> "$out/conditions.tsv"
  elapsed=$((SECONDS-start))
  printf '%s\t%s\t%s\n' "$group" "$elapsed" "$status" >> "$out/times.tsv"
  if (( status )); then
    if [[ $target != quality && $target != fling ]]; then cat "$out/$group.log"; fi
    echo "$group 失敗，耗時 $elapsed 秒" >&2
    if (( status > failed )); then failed=$status; fi
  else
    grep -E 'All tests passed!|^FUZZ |^SOAK DONE |^EXIT SUMMARY |^GC |^RETURN |^PIXELS ' "$out/$group.log" || true
    echo "$group 通過，耗時 $elapsed 秒"
  fi
done
if [[ -n ${traces:-} ]]; then
  status=0
  "${PY:-python3}" tool/phone_trace/reader_raster_report.py "$traces" "$out/android" || status=$?
  if (( status > failed )); then failed=$status; fi
  echo "裝置結果 $out/android"
fi
echo "總共 $((SECONDS-total)) 秒，逐組耗時見 $out/times.tsv"
exit "$failed"
