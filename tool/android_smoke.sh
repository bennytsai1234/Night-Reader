#!/usr/bin/env bash
# 基本功能檢查：把 APK 裝上已經開好的 Android 模擬器，跑 .maestro/smoke.yaml，最後確認
# 夜讀沒有留下崩潰日誌。每一段印出過或沒過。給了上一版的 APK 時照讀者更新的路徑：先裝
# 上一版開一次，再蓋上這一版，會經過資料庫升級。
#
#   tool/android_smoke.sh <apk> <輸出資料夾> [上一版的 apk]
set -uo pipefail

apk=$1
out=$2
previous=${3:-}
root=$(cd "$(dirname "$0")/.." && pwd)
package=com.inkpage.reader
mkdir -p "$out"
failed=0

echo "== 模擬器支援的架構：$(adb shell getprop ro.product.cpu.abilist | tr -d '\r')"

if [[ -n "$previous" ]]; then
  if ! adb install "$previous"; then
    echo "::error::上一版的 APK 裝不上"
    exit 1
  fi
  adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 >/dev/null
  # 第一次開要建資料庫，模擬器又在轉譯 ARM。
  sleep 40
  if [[ -z "$(adb shell pidof "$package" | tr -d '\r')" ]]; then
    echo "::error::上一版打開後就結束了"
    exit 1
  fi
  adb shell am force-stop "$package"
  echo "== 過：上一版裝好、開過一次"
fi

if adb install -r "$apk"; then
  echo "== 過：這一版裝得上"
else
  echo "::error::這一版的 APK 裝不上"
  exit 1
fi

started=$SECONDS
if (cd "$out" && maestro test "$root/.maestro/smoke.yaml" --format junit --output "$out/report.xml"); then
  echo "== 過：照讀者的操作走完一遍（$((SECONDS - started)) 秒）"
else
  echo "::error::沒走完，每一步的截圖與紀錄在 artifact android-smoke"
  failed=1
fi

adb exec-out screencap -p > "$out/last.png" || true

crashes=$(adb shell "ls /sdcard/Android/data/$package/files/ 2>/dev/null" | tr -d '\r' | grep '^crash-' || true)
if [[ -n "$crashes" ]]; then
  echo "::error::夜讀留下了崩潰日誌：$crashes"
  for name in $crashes; do
    adb pull "/sdcard/Android/data/$package/files/$name" "$out/" >/dev/null || true
  done
  failed=1
else
  echo "== 過：沒有崩潰日誌"
fi

exit "$failed"
