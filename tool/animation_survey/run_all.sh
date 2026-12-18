#!/usr/bin/env bash
# 依序錄每一區（淺色、深色），每區錄完就做成儀表板頁、刪掉原始畫面。
# 用法：bash tool/animation_survey/run_all.sh [區 ...]（預設全部）
# 量字貼圖：SURVEY_GLYPH=1 SURVEY_ONLY=<一個鍵> bash tool/animation_survey/run_all.sh <區>
# （字貼圖整個程序共用，一次只量一個鍵；不和 FRAME_GC=1 一起開）。
# Linux 每輪在 /var/tmp 建獨立目錄，或用 NR_SURVEY_ROOT 指定硬碟位置。
# 每區做頁面時一併找收尾跳變與過程跳變，印出 JUMP 開頭的行。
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
  tmp=$(cygpath -w "$root/tmp")
elif [[ $OSTYPE == linux* ]]; then
  root=${NR_SURVEY_ROOT:-}
  if [[ -z $root ]]; then
    root=$(mktemp -d /var/tmp/night-reader-survey.XXXXXXXX) || exit 1
  fi
  NR_SURVEY_ROOT=$(nr_disk_dir "$root") || exit 1
  root=$NR_SURVEY_ROOT
  tmp=$(nr_disk_dir "$root/tmp") || exit 1
  nr_disk_dir "$root/pages" >/dev/null || exit 1
  mkdir -p .local && printf '%s\n' "$root" > .local/last-survey || exit 1
else
  NR_SURVEY_ROOT="${NR_SURVEY_ROOT:-${TMPDIR:-/var/tmp}/night-reader-survey}"
  root=$NR_SURVEY_ROOT
  tmp=$root/tmp
fi
export NR_SURVEY_ROOT
# 錄影寫在系統暫存區：Windows 的 Dart 看 TEMP、TMP，Linux 看 TMPDIR。
export TEMP="$tmp" TMP="$tmp" TMPDIR="$tmp"
# Windows 的 python3 常是商店的空殼，先找 python。
python=$(command -v python || command -v python3)
echo "錄影與頁面放在 $root"
unset SURVEY_DRY
# 量字貼圖要 Impeller 與 VM service，而且一次只能量一個鍵：字貼圖整個程序
# 共用，同一程序前面畫過的字，後面再量就沒有新字。
glyph_flags=()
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
  glyph_flags=(--enable-impeller --enable-vmservice)
fi
mkdir -p "$root/tmp" "$root/logs"
areas=("$@")
[ ${#areas[@]} -eq 0 ] && areas=(tabs launch launch2 shelf book reader search explore download sources mine mine2)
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
      ${glyph_flags[@]+"${glyph_flags[@]}"} \
      "test/animation_survey/${area}_survey_test.dart" -r expanded --timeout 30m > "$root/logs/$area-$mode.log" 2>&1
    status=$?
    grep -E "^SURVEY|^FRAME_ENV|Some tests failed|EXCEPTION|Expected:|Test failed" "$root/logs/$area-$mode.log"
    echo "AREA $i/$total $area $mode 結束 exit=$status $(date +%H:%M:%S)"
    [ "$status" -eq 0 ] || failed+=("$area $mode 錄影")
  done
  # grep 沒有對到任何一行時也是非 0，所以看的是 make_pages.py 自己的結束碼。
  "$python" "$here/make_pages.py" "$area" 2>&1 | grep -E "^PAGE|^JUMP|Error|缺少"
  [ "${PIPESTATUS[0]}" -eq 0 ] || failed+=("$area 頁面")
done
"$python" "$here/make_pages.py" --overview || failed+=("總覽資料")
"$python" "$here/overview.py" || failed+=("總覽頁面")
if [ ${#failed[@]} -gt 0 ]; then
  echo "沒有全部完成："
  printf '  %s\n' "${failed[@]}"
  exit 1
fi
echo "ALL DONE"
