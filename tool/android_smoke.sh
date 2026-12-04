#!/usr/bin/env bash
# 基本功能檢查：把 APK 裝上已經開好的 Android 模擬器，發一則測試通知，跑
# .maestro/smoke.yaml，最後確認夜讀沒有留下崩潰日誌。每一段印出過或沒過。
#
#   tool/android_smoke.sh <apk> <輸出資料夾>
set -uo pipefail

apk=$1
out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
package=com.inkpage.reader
mkdir -p "$out"
failed=0

echo "== 模擬器支援的架構：$(adb shell getprop ro.product.cpu.abilist | tr -d '\r')"

if adb install -r "$apk"; then
  echo "== 過：ARM 的 APK 裝得上這台模擬器"
else
  echo "::error::ARM 的 APK 裝不上這台模擬器"
  exit 1
fi

# 通知欄那一段要看到這則通知。
adb shell "cmd notification post -t '夜讀基本功能檢查' smoke-test 'from-ci'"

# 跑一份 Maestro 步驟檔，印過或沒過。
run_flow() {
  local name=$1 what=$2 started=$SECONDS
  if (cd "$out" && maestro test "$root/.maestro/$name.yaml" --format junit --output "$out/$name.xml"); then
    echo "== 過：$what（$((SECONDS - started)) 秒）"
  else
    echo "::error::沒過：$what，截圖與每一步的紀錄在 artifact"
    failed=1
  fi
}

run_flow smoke "書架、我的、閱讀偏好、發現走一遍"
run_flow notification-swipe "從頂端往下滑拉出通知欄"
adb shell input keyevent HOME
adb shell cmd statusbar expand-notifications
run_flow notification-adb "用 adb 展開通知欄"
adb shell cmd statusbar collapse

adb exec-out screencap -p > "$out/99-last.png" || true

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
