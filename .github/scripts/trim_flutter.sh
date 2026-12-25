#!/bin/bash
# 刪掉 Flutter SDK 裡測試、analyze 與 build_runner 用不到的平台檔。快取在 job 結束時
# 才存，所以存下來的是刪過的；從快取還原的已經沒有這些檔，再跑一次沒有作用。
# Flutter 需要某個平台檔時會自己重新下載，漏了也只是變慢。
set -euo pipefail
cd "$FLUTTER_ROOT/bin/cache"
rm -rf artifacts/engine/{android,ios,darwin,windows}* \
  artifacts/engine/linux-*-{profile,release} flutter_web_sdk
