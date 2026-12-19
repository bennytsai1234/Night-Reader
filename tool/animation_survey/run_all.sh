#!/usr/bin/env bash
# 逐區巡檢淺色和深色：固定時鐘逐幀讀實際畫上去的位置、大小與透明度
# （`test/animation_survey/survey_samples.dart`），找收尾跳變與過程跳變，印出 JUMP
# 開頭的行（`collect.py`、`jumps.py`），每步另印一行 SAMPLES：畫面在變、取樣值卻沒變
# 的幀數（數值看不到的變化），最後做一頁總覽（`overview.py`）。
# 用法：bash tool/animation_survey/run_all.sh [--metrics] [區 ...]（預設全部）
# --metrics 不取樣，只量工作量。FRAME_GC=1 或 FRAME_CPU=1 將診斷摘要寫進各區的淺深色日誌。
# 量字貼圖：SURVEY_GLYPH=1 SURVEY_ONLY=<一個鍵> bash tool/animation_survey/run_all.sh <區>
# （字貼圖整個程序共用，一次只量一個鍵；不和 FRAME_GC=1 一起開）。
# Linux 每輪在 /var/tmp 建獨立目錄，或用 NR_SURVEY_ROOT 指定硬碟位置。
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.." || exit 1
source "$here/../test_resources.sh" || exit 1
nr_test_slot || exit 1
# Windows（Git Bash）用 cygpath 換路徑寫法；Linux、macOS 沒有 cygpath，路徑照原樣。
if command -v cygpath >/dev/null 2>&1; then
  if [ -z "${NR_SURVEY_ROOT:-}" ]; then
    if [ -d /d ]; then NR_SURVEY_ROOT='D:/nr-survey'; else NR_SURVEY_ROOT="$(cygpath -m "$TEMP")/night-reader-survey"; fi
  fi
  root=$(cygpath -u "$NR_SURVEY_ROOT")
else
  root=${NR_SURVEY_ROOT:-/var/tmp}
fi
root=$(nr_disk_dir "$root") || exit 1
root=$(mktemp -d "$root/night-reader-survey.XXXXXXXX") || exit 1
NR_SURVEY_ROOT=$root
if command -v cygpath >/dev/null 2>&1; then
  NR_SURVEY_ROOT=$(cygpath -m "$root")
fi
mkdir -p .local && printf '%s\n' "$NR_SURVEY_ROOT" > .local/last-survey || exit 1
export NR_SURVEY_ROOT
# Windows 的 python3 常是商店的空殼，先找 python。
python=$(command -v python || command -v python3)
output=checks
case ${1:-} in
  --metrics) output=metrics; shift ;;
esac
echo "巡檢結果 $output $root"
unset SURVEY_DRY
if [[ $output == metrics ]]; then
  if [[ ${SURVEY_GLYPH:-} == 1 ]]; then
    echo "字貼圖要取樣，請用預設巡檢" >&2
    exit 2
  fi
  export SURVEY_DRY=1 SURVEY_WARM=1
fi
# 量字貼圖要 Impeller 與 VM service，而且一次只能量一個鍵：字貼圖整個程序
# 共用，同一程序前面畫過的字，後面再量就沒有新字。
sampling_flags=()
if [ "${SURVEY_GLYPH:-}" = 1 ]; then
  if [ "${FRAME_GC:-}" = 1 ]; then
    echo "SURVEY_GLYPH=1 不能和 FRAME_GC=1 一起開：兩者都要改時間軸的設定" >&2
    exit 2
  fi
  case "${SURVEY_ONLY:-}" in
    '' | *,*)
      echo "SURVEY_GLYPH=1 要同時給 SURVEY_ONLY 只有一個鍵（例如 SURVEY_ONLY=shelf18）" >&2
      exit 2
      ;;
  esac
  sampling_flags=(--enable-impeller --enable-vmservice)
elif [[ ${FRAME_GC:-} == 1 || ${FRAME_CPU:-} == 1 ]]; then
  sampling_flags=(--enable-vmservice)
fi
mkdir -p "$root/samples" "$root/logs" || exit 1
areas=("$@")
[ ${#areas[@]} -eq 0 ] && areas=(tabs launch launch2 shelf book reader search explore download sources mine mine2)
if [[ -n ${SURVEY_ONLY:-} ]]; then
  selected=$("$python" "$here/collect.py" --areas "${areas[@]}") || exit 1
  read -r -a areas <<< "$selected"
fi
total=${#areas[@]}
i=0
# 沒取樣成或判讀失敗的；有一項就照樣跑完其他區，最後列出來、以非 0 結束。
failed=()
for area in "${areas[@]}"; do
  i=$((i + 1))
  for mode in light dark; do
    echo "AREA $i/$total $area $mode 開始 $(date +%H:%M:%S)"
    nr_wait_memory || exit 1
    SURVEY_MODE=$mode flutter test -j 1 --run-skipped -t animation_survey \
      ${sampling_flags[@]+"${sampling_flags[@]}"} \
      "test/animation_survey/${area}_survey_test.dart" -r expanded --timeout 30m > "$root/logs/$area-$mode.log" 2>&1
    status=$?
    grep -E "^SURVEY|^FRAME_ENV|Some tests failed|EXCEPTION|Expected:|Test failed" "$root/logs/$area-$mode.log"
    echo "AREA $i/$total $area $mode 結束 exit=$status $(date +%H:%M:%S)"
    if (( status )); then
      failed+=("$area $mode 取樣失敗、不完整或沒有符合步驟")
    fi
  done
  if [[ $output == metrics ]]; then continue; fi
  if [[ -n ${SURVEY_ONLY:-} ]] && ! grep -q "^SURVEY $area/" "$root/logs/$area-light.log"; then continue; fi
  "$python" "$here/collect.py" "$area" || failed+=("$area 判讀")
done
SURVEY_OUTPUT=$output "$python" "$here/collect.py" --coverage "${areas[@]}" || failed+=("步驟或總覽不完整")
if [[ $output == checks ]]; then
  "$python" "$here/overview.py" || failed+=("總覽頁面")
fi
if [ ${#failed[@]} -gt 0 ]; then
  echo "沒有全部完成："
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "ALL DONE"
