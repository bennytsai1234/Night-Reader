#!/usr/bin/env bash
# 逐區巡檢淺色和深色，預設串流分析跳變，不寫逐幀錄影。
# 用法：bash tool/animation_survey/run_all.sh [--metrics|--viewer] [區 ...]（預設全部）
# FRAME_GC=1 或 FRAME_CPU=1 將診斷摘要寫進各區的淺深色日誌，可配 --metrics 免讀像素。
# 量字貼圖：SURVEY_GLYPH=1 SURVEY_ONLY=<一個鍵> bash tool/animation_survey/run_all.sh <區>
# （字貼圖整個程序共用，一次只量一個鍵；不和 FRAME_GC=1 一起開）。
# Linux 每輪在 /var/tmp 建獨立目錄，或用 NR_SURVEY_ROOT 指定硬碟位置。
# --metrics 只量工作量，不檢查像素。--viewer 另做播放頁。預設找收尾跳變與過程跳變，印出 JUMP 開頭的行。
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
tmp=$root/tmp
if command -v cygpath >/dev/null 2>&1; then
  NR_SURVEY_ROOT=$(cygpath -m "$root")
  tmp=$(cygpath -w "$tmp")
fi
mkdir -p .local && printf '%s\n' "$NR_SURVEY_ROOT" > .local/last-survey || exit 1
export NR_SURVEY_ROOT
# 錄影寫在系統暫存區：Windows 的 Dart 看 TEMP、TMP，Linux 看 TMPDIR。
export TEMP="$tmp" TMP="$tmp" TMPDIR="$tmp"
# Windows 的 python3 常是商店的空殼，先找 python。
python=$(command -v python || command -v python3)
output=checks
case ${1:-} in
  --metrics) output=metrics; shift ;;
  --viewer) output=viewer; shift ;;
esac
echo "巡檢結果 $output $root"
unset SURVEY_DRY SURVEY_PIXEL_PYTHON
if [[ $output == checks ]]; then
  export SURVEY_PIXEL_PYTHON="$python"
  if command -v cygpath >/dev/null 2>&1; then
    SURVEY_PIXEL_PYTHON=$(cygpath -m "$python")
  fi
fi
if [[ $output == metrics ]]; then
  if [[ ${SURVEY_GLYPH:-} == 1 ]]; then
    echo "字貼圖取樣請用預設巡檢或 --viewer" >&2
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
mkdir -p "$root/tmp" "$root/logs" "$root/pages" || exit 1
areas=("$@")
[ ${#areas[@]} -eq 0 ] && areas=(tabs launch launch2 shelf book reader search explore download sources mine mine2)
if [[ -n ${SURVEY_ONLY:-} ]]; then
  selected=$("$python" "$here/make_pages.py" --areas "${areas[@]}") || exit 1
  read -r -a areas <<< "$selected"
fi
total=${#areas[@]}
i=0
# 沒錄成或沒做成頁面的；有一項就照樣錄完其他區，最後列出來、以非 0 結束。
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
  # grep 沒有對到任何一行時也是非 0，所以看的是 make_pages.py 自己的結束碼。
  SURVEY_OUTPUT=$output "$python" "$here/make_pages.py" "$area" 2>&1 | grep -E "^PAGE|^JUMP|Error|缺少"
  [ "${PIPESTATUS[0]}" -eq 0 ] || failed+=("$area 判讀")
done
SURVEY_OUTPUT=$output "$python" "$here/make_pages.py" --coverage "${areas[@]}" || failed+=("步驟或總覽不完整")
if [[ $output == viewer ]]; then
  "$python" "$here/overview.py" || failed+=("總覽頁面")
fi
if [ ${#failed[@]} -gt 0 ]; then
  echo "沒有全部完成："
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "ALL DONE"
