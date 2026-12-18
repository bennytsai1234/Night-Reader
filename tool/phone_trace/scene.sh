#!/usr/bin/env bash
# 在使用者手機上錄一個場景：開始 Perfetto 系統追蹤（DUR 毫秒），照步驟檔的每一行
# 操作手機（adb shell 指令，或 `sleep 秒數`），拉回追蹤與截圖，列出動畫中的掉幀。
#
# 用法：tool/phone_trace/scene.sh 名稱 步驟檔 [DUR毫秒]
# 輸出：$OUT/scene-名稱.pftrace 與 .png（OUT 預設 $TEMP/night-reader-phone，在 repo 外）。
# 先照 docs/agents/phone.md 連上手機；steps/ 的座標是使用者那支手機（1260×2800）的。
# 模擬器（docs/agents/emulator.md「找卡頓」）：ANDROID_SERIAL 選裝置、NR_PACKAGE 給套件名、
# PY 給裝了 perfetto 的 python，步驟檔用 steps-emulator/（1080×2424）。
# 步驟檔裡的 PKG 換成 NR_PACKAGE。NR_CPU=1 時同時錄 Dart CPU 取樣（cpu_scene.dart、cpu_frames.py）。
set -eo pipefail
export MSYS_NO_PATHCONV=1
here="$(cd "$(dirname "$0")" && pwd)"
out="${OUT:-${TEMP:-/tmp}/night-reader-phone}"
mkdir -p "$out"
# MSYS_NO_PATHCONV 關掉了 Git Bash 的路徑轉換，交給 adb 與 python 的路徑要自己轉成 Windows 的。
if command -v cygpath >/dev/null; then here="$(cygpath -m "$here")"; out="$(cygpath -m "$out")"; fi
name="$1"; steps="$2"; dur="${3:-8000}"
pkg="${NR_PACKAGE:-com.inkpage.reader}"
export NR_PACKAGE="$pkg"
py="${PY:-python}"
dev="/data/misc/perfetto-traces/scene-$name.pftrace"
adb shell rm -f "$dev"
sed -e "s/duration_ms: 14000/duration_ms: $dur/" -e "s/atrace_apps: \"com.inkpage.reader\"/atrace_apps: \"$pkg\"/" "$here/trace.cfg" | adb shell perfetto --background --txt -c - -o "$dev" >/dev/null
sleep 1
if [ -n "$NR_CPU" ]; then
  # 同時開 Dart CPU 取樣，由 cpu_scene.dart 照步驟檔操作（profile 版才有）。
  (cd "$here/../.." && dart --packages=.dart_tool/package_config.json tool/phone_trace/cpu_scene.dart \
    "$steps" "$pkg" "$out/scene-$name.cpu.json" > "$out/scene-$name.cpu.txt")
else
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [ -z "$line" ] && continue
    line="${line//PKG/$pkg}"
    case "$line" in
      sleep*) eval "$line" ;;
      *) adb shell "$line" < /dev/null ;;
    esac
  done < "$steps"
fi
# 等追蹤寫完。
for _ in $(seq 1 40); do
  if ! adb shell pidof perfetto >/dev/null 2>&1; then break; fi
  sleep 1
done
adb pull "$dev" "$out/scene-$name.pftrace" >/dev/null
adb exec-out screencap -p > "$out/scene-$name.png"
echo "== $name → $out/scene-$name.pftrace"
report=$("$py" "$here/hitches.py" "$out/scene-$name.pftrace" 2>&1) || {
  status=$?
  printf '%s\n' "$report" >&2
  exit "$status"
}
grep -v Downloading <<< "$report"
