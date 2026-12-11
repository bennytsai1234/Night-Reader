#!/usr/bin/env bash
# 設計語言盤點：依序拍每一組設定，拍完搬到 D:/nr-design-audit/shots/<組名>/
set -u
W=D:/worktrees/Night-Reader/benny-39af4da5-0ddecb353a5ef87e
OUT=/d/nr-design-audit/shots
SRC="$(cygpath -u "$TEMP")/night-reader-screens"
cd "$W" || exit 1
mkdir -p "$OUT"
runs=()
runs+=("default-light|SHOT_GLASS=solid SHOT_MODE=light")
runs+=("default-dark|SHOT_GLASS=solid SHOT_MODE=dark")
for st in plain paper tea kraft bamboo bean; do for m in light dark; do
  runs+=("style-$st-$m|SHOT_GLASS=solid SHOT_MODE=$m SHOT_STYLE=$st SHOT_ONLY=s01,s07,r01,r02")
done; done
for m in light dark; do
  runs+=("glass-$m|SHOT_GLASS=glass SHOT_MODE=$m SHOT_ONLY=s01,s05,s07,s09,r02,m01")
  runs+=("tablet-$m|SHOT_GLASS=solid SHOT_MODE=$m SHOT_SIZE=1280x880 SHOT_ONLY=s01,s02,s06,s07,s08,s09,s12,s15")
done
n=${#runs[@]}; i=0
for r in "${runs[@]}"; do
  i=$((i+1)); name=${r%%|*}; envs=${r#*|}
  if [ -d "$OUT/$name" ] && [ -n "$(ls -A "$OUT/$name" 2>/dev/null)" ]; then echo "[$i/$n] $name 已有，略過"; continue; fi
  echo "[$i/$n] $name 開始 $(date +%T)"
  touch "$OUT/.mark"
  env $envs tool/flutter_test.sh --run-skipped -t screens test/screens/app_screens_test.dart > "$OUT/$name.log" 2>&1
  rc=$?
  mkdir -p "$OUT/$name"
  find "$SRC" -maxdepth 1 -type f \( -name '*.png' -o -name '*.json' \) -newer "$OUT/.mark" -exec mv {} "$OUT/$name/" \;
  cnt=$(ls "$OUT/$name" | grep -c '\.png$')
  echo "[$i/$n] $name 結束 rc=$rc 圖 $cnt 張 $(date +%T)"
  [ $rc -ne 0 ] && grep -nE "Error|Exception|FAILED|failed" "$OUT/$name.log" | head -20
done
echo 全部完成
