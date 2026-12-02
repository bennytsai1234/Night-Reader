#!/bin/sh
# tool/frame_budget_compare.sh 對照表的測試：用假的測試輸出檢查彙整，ci.yml 會執行。
# 執行：sh tool/frame_budget_compare_test.sh
set -eu

tool="$(cd "$(dirname "$0")" && pwd)/frame_budget_compare.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 「發現→書架」在同一次輸出裡出現兩次，要分開算；「新情境」只有改後才有；
# 「舊格式」是改前/改後的量測工具還不會印新欄位；改前的「發現→書架」還不會印主執行緒合計；
# 改前印「扣掉資料庫、排版切片照實算後」，改後印「排版切片照實算後」，兩種都要讀；
# 尖峰幀的明細行要略過。FRAME_ENV 印在表上方，舊版沒有的用 frame-env 補。
cat > "$work/base.log" <<'EOF'
FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
00:01 +0: loading
第一輪 書架→發現：95 幀，中位數 0.3ms，最大 113.6ms，超過 4.2ms 的 7 幀，主執行緒合計 412.5ms
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 11.2ms（第 3 幀）、最忙一幀（judged）9.0ms（第 5 幀）、超過 4.2ms 的 6 幀（扣掉資料庫、排版切片照實算後 5 幀）、重建元件合計 320 個、最多 120 個（第 7 幀）；靜止時 63 幀，最大 113.6ms（第 -1 幀）、超過 4.2ms 的 1 幀
  第 3 幀［動］（換頁） 11.2ms：幀前 0.1、幀 10.8、幀後 0.2、非同步 0.2
第一輪 發現→書架：95 幀，中位數 0.3ms，最大 24.5ms，超過 4.2ms 的 7 幀
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 24.5ms（第 2 幀）、最忙一幀（judged）18.0ms（第 2 幀）、超過 4.2ms 的 7 幀（扣掉資料庫、排版切片照實算後 7 幀）、重建元件合計 700 個、最多 400 個（第 2 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
  動畫中舊生區回收停頓 1 次：第 2 幀 1 次 3.0ms
第一輪 發現→書架：95 幀，中位數 0.2ms，最大 12.3ms，超過 4.2ms 的 3 幀
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 12.3ms（第 2 幀）、最忙一幀（judged）10.0ms（第 2 幀）、超過 4.2ms 的 3 幀（扣掉資料庫、排版切片照實算後 3 幀）、重建元件合計 100 個、最多 50 個（第 2 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
舊格式：95 幀，中位數 0.3ms，最大 20.0ms，超過 8ms 的 2 幀
  動畫中 31 幀，最大 20.0ms（第 2 幀）、超過 8ms 的 2 幀（扣掉資料庫、排版切片照實算後 7 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 8ms 的 0 幀
EOF
cat > "$work/head.log" <<'EOF'
FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
第一輪 書架→發現：95 幀，中位數 0.2ms，最大 50.0ms，超過 4.2ms 的 2 幀，主執行緒合計 230.0ms
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 4.0ms（第 3 幀）、最忙一幀（judged）4.0ms（第 3 幀）、超過 4.2ms 的 0 幀（排版切片照實算後 0 幀）、重建元件合計 0 個、最多 0 個（第 3 幀）；靜止時 63 幀，最大 50.0ms（第 -1 幀）、超過 4.2ms 的 2 幀
第一輪 發現→書架：95 幀，中位數 0.3ms，最大 9.0ms，超過 4.2ms 的 1 幀，主執行緒合計 80.1ms
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 9.0ms（第 2 幀）、最忙一幀（judged）8.0ms（第 2 幀）、超過 4.2ms 的 1 幀（扣掉資料庫、排版切片照實算後 1 幀）、重建元件合計 50 個、最多 10 個（第 2 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
  動畫中舊生區回收停頓 2 次：第 2 幀 2 次 3.5ms
第一輪 發現→書架：95 幀，中位數 0.2ms，最大 8.0ms，超過 4.2ms 的 2 幀
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 8.0ms（第 2 幀）、最忙一幀（judged）7.0ms（第 2 幀）、超過 4.2ms 的 2 幀（扣掉資料庫、排版切片照實算後 12 幀）、重建元件合計 30 個、最多 5 個（第 2 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
舊格式：95 幀，中位數 0.3ms，最大 3.0ms，超過 4.2ms 的 0 幀
  動畫中（不含點下去後的第 0 幀） 31 幀，最大 3.0ms（第 2 幀）、最忙一幀（judged）3.0ms（第 2 幀）、超過 4.2ms 的 0 幀（扣掉資料庫、排版切片照實算後 0 幀）、重建元件合計 0 個、最多 0 個（第 2 幀）；靜止時 63 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
新情境：10 幀，中位數 1.0ms，最大 2.0ms，超過 4.2ms 的 0 幀，主執行緒合計 12.0ms
  動畫中（不含點下去後的第 0 幀） 9 幀，最大 2.0ms（第 1 幀）、最忙一幀（judged）2.0ms（第 1 幀）、超過 4.2ms 的 0 幀（扣掉資料庫、排版切片照實算後 0 幀）、重建元件合計 20 個、最多 2 個（第 1 幀）；靜止時 1 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀
  動畫中舊生區回收停頓 1 次：第 1 幀 1 次 1.0ms
沒有動畫：10 幀，中位數 1.0ms，最大 9.0ms，超過 4.2ms 的 1 幀
  動畫中（不含點下去後的第 0 幀） 0 幀；靜止時 10 幀，最大 9.0ms（第 0 幀）、超過 4.2ms 的 1 幀
EOF

expected='改前 FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
改後 FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
| 情境 | 動畫中超過 4.2ms 的幀（判定） 改前 → 改後 | 主執行緒合計（ms） 改前 → 改後 | 動畫中最忙一幀（judged，ms） 改前 → 改後 | 動畫中重建元件數（合計／單幀最多） 改前 → 改後 | 動畫中舊生區回收停頓（次） 改前 → 改後 |
|---|---|---|---|---|---|
| 第一輪 書架→發現 | 5 → 0 | 412.5 → 230.0 | 9.0 → 4.0 | 320／120 → 0／0 | — → — |
| 第一輪 發現→書架 | 7 → 1 | — → 80.1 | 18.0 → 8.0 | 700／400 → 50／10 | 1 → 2 |
| 第一輪 發現→書架（第 2 次） | 3 → 12 | — → — | 10.0 → 7.0 | 100／50 → 30／5 | — → — |
| 舊格式 | 7 → 0 | — → — | — → 3.0 | — → 0／0 | — → — |
| 新情境 | — → 0 | — → 12.0 | — → 2.0 | — → 20／2 | — → 1 |
| 沒有動畫 | — → 0 | — → — | — → — | — → — | — → — |'

if actual=$(bash "$tool" summarize "$work" 2>&1) && [ "$actual" = "$expected" ]; then
  echo 'ok   對照表'
else
  printf 'FAIL 對照表\n  expected:\n%s\n  actual:\n%s\n' "$expected" "$actual" >&2
  exit 1
fi

mkdir "$work/empty"
: > "$work/empty/base.log"
: > "$work/empty/head.log"
if bash "$tool" summarize "$work/empty" > /dev/null 2>&1; then
  echo 'FAIL 沒有摘要行時要失敗' >&2
  exit 1
fi
echo 'ok   沒有摘要行時失敗'

# 改前沒有這些測試檔：只有改後的 log 也要印得出表。
mkdir "$work/head-only"
cp "$work/head.log" "$work/head-only/"
expected='改後 FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
| 情境 | 動畫中超過 4.2ms 的幀（判定） 改前 → 改後 | 主執行緒合計（ms） 改前 → 改後 | 動畫中最忙一幀（judged，ms） 改前 → 改後 | 動畫中重建元件數（合計／單幀最多） 改前 → 改後 | 動畫中舊生區回收停頓（次） 改前 → 改後 |
|---|---|---|---|---|---|
| 第一輪 書架→發現 | — → 0 | — → 230.0 | — → 4.0 | — → 0／0 | — → — |
| 第一輪 發現→書架 | — → 1 | — → 80.1 | — → 8.0 | — → 50／10 | — → 2 |
| 第一輪 發現→書架（第 2 次） | — → 12 | — → — | — → 7.0 | — → 30／5 | — → — |
| 舊格式 | — → 0 | — → — | — → 3.0 | — → 0／0 | — → — |
| 新情境 | — → 0 | — → 12.0 | — → 2.0 | — → 20／2 | — → 1 |
| 沒有動畫 | — → 0 | — → — | — → — | — → — | — → — |'
if actual=$(bash "$tool" summarize "$work/head-only" 2>&1) && [ "$actual" = "$expected" ]; then
  echo 'ok   只有改後'
else
  printf 'FAIL 只有改後\n  expected:\n%s\n  actual:\n%s\n' "$expected" "$actual" >&2
  exit 1
fi

# 改前是舊版、log 裡沒有 FRAME_ENV：用開跑前寫下的 frame-env 補在表上方。
mkdir "$work/old-env"
cat > "$work/old-env/base.log" <<'EOF'
舊情境：10 幀，中位數 1.0ms，最大 2.0ms，超過 4.2ms 的 0 幀，主執行緒合計 10.0ms
  動畫中（不含點下去後的第 0 幀） 9 幀，最大 2.0ms（第 1 幀）、超過 4.2ms 的 0 幀（排版切片照實算後 0 幀）；靜止時 1 幀
EOF
cat > "$work/old-env/head.log" <<'EOF'
舊情境：10 幀，中位數 1.0ms，最大 2.0ms，超過 4.2ms 的 0 幀，主執行緒合計 10.0ms
  動畫中（不含點下去後的第 0 幀） 9 幀，最大 2.0ms（第 1 幀）、最忙一幀（judged）1.0ms（第 1 幀）、超過 4.2ms 的 0 幀（排版切片照實算後 0 幀）、重建元件合計 9 個、最多 1 個（第 1 幀）；靜止時 1 幀
EOF
echo 'FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後' > "$work/old-env/frame-env"
expected='改前 FRAME_ENV 頻率上限 1200000／3400000（35%），加速關閉：超過 4.2ms 的幀數會偏高，只比同一時段的改前改後
| 情境 | 動畫中超過 4.2ms 的幀（判定） 改前 → 改後 | 主執行緒合計（ms） 改前 → 改後 | 動畫中最忙一幀（judged，ms） 改前 → 改後 | 動畫中重建元件數（合計／單幀最多） 改前 → 改後 |
|---|---|---|---|---|
| 舊情境 | 0 → 0 | 10.0 → 10.0 | — → 1.0 | — → 9／1 |'
if actual=$(bash "$tool" summarize "$work/old-env" 2>&1) && [ "$actual" = "$expected" ]; then
  echo 'ok   舊版沒有 FRAME_ENV 時用 frame-env 補'
else
  printf 'FAIL 舊版 FRAME_ENV\n  expected:\n%s\n  actual:\n%s\n' "$expected" "$actual" >&2
  exit 1
fi

# 每一邊跑了好幾次（FRAME_REPEAT）：每一格照次序列出每一次。
mkdir "$work/repeat"
for run in base head base-2 head-2 base-3; do
  case $run in
    base-2) n=4 ;;
    head*) n=0 ;;
    *) n=1 ;;
  esac
  cat > "$work/repeat/$run.log" <<EOF
骨架呼吸：57 幀，中位數 2.0ms，最大 9.0ms，超過 4.2ms 的 $n 幀，主執行緒合計 $n.5ms
  動畫中（不含點下去後的第 0 幀） 57 幀，最大 9.0ms（第 60 幀）、最忙一幀（judged）$n.0ms（第 60 幀）、超過 4.2ms 的 $n 幀（扣掉資料庫、排版切片照實算後 $n 幀）、重建元件合計 $((n * 10)) 個、最多 $n 個（第 60 幀）；靜止時 0 幀
EOF
done
expected='| 情境 | 動畫中超過 4.2ms 的幀（判定） 改前 → 改後 | 主執行緒合計（ms） 改前 → 改後 | 動畫中最忙一幀（judged，ms） 改前 → 改後 | 動畫中重建元件數（合計／單幀最多） 改前 → 改後 |
|---|---|---|---|---|
| 骨架呼吸 | 1、4、1 → 0、0 | 1.5、4.5、1.5 → 0.5、0.5 | 1.0、4.0、1.0 → 0.0、0.0 | 10／1、40／4、10／1 → 0／0、0／0 |'
if actual=$(bash "$tool" summarize "$work/repeat" 2>&1) && [ "$actual" = "$expected" ]; then
  echo 'ok   跑了好幾次'
else
  printf 'FAIL 跑了好幾次\n  expected:\n%s\n  actual:\n%s\n' "$expected" "$actual" >&2
  exit 1
fi

# 整支跑一遍：暫時的 repo 有兩個提交，flutter 換成假的，鎖放在自己的暫存資料夾。
# FAKE_FLUTTER 決定假 flutter 怎麼結束：ok 印一行摘要、fail 印完摘要後失敗、
# interrupt 對整支指令送 Ctrl+C 後自己正常結束（flutter test 收到 Ctrl+C 就是這樣）。
repo="$work/repo"
mkdir -p "$repo/test/frame_budget" "$work/bin" "$work/tmp"
cat > "$work/bin/flutter" <<'EOF'
#!/bin/sh
echo "情境：10 幀，中位數 1.0ms，最大 2.0ms，超過 4.2ms 的 0 幀，主執行緒合計 10.0ms"
echo "  動畫中（不含點下去後的第 0 幀） 9 幀，最大 2.0ms（第 1 幀）、最忙一幀（judged）1.5ms（第 1 幀）、超過 4.2ms 的 0 幀（扣掉資料庫、排版切片照實算後 0 幀）、重建元件合計 9 個、最多 1 個（第 1 幀）；靜止時 1 幀，最大 1.0ms（第 -1 幀）、超過 4.2ms 的 0 幀"
case $FAKE_FLUTTER in
  fail) exit 1 ;;
  interrupt) kill -INT "$(cut -d' ' -f1 "$TMPDIR/night-reader-frame-budget.lock/owner")" ;;
esac
EOF
chmod +x "$work/bin/flutter"
(
  cd "$repo"
  git init -q
  echo a > test/frame_budget/a_test.dart
  git add . && git -c user.name=t -c user.email=t@t commit -q -m base
  echo b > test/frame_budget/a_test.dart
  git -c user.name=t -c user.email=t@t commit -q -am head
)
compare() {
  (cd "$repo" && PATH="$work/bin:$PATH" TMPDIR="$work/tmp" FAKE_FLUTTER=$1 bash "$tool" HEAD~1 test/frame_budget/a_test.dart 2>&1)
}
lock="$work/tmp/night-reader-frame-budget.lock"
clean() {
  [ ! -e "$lock" ] && [ "$(git -C "$repo" worktree list | wc -l)" -eq 1 ]
}

if out=$(compare ok) && printf '%s\n' "$out" | grep -q '^| 情境 | 0 → 0 | 10.0 → 10.0 | 1.5 → 1.5 | 9／1 → 9／1 |' && clean; then
  echo 'ok   整支跑完，鎖與暫時的 worktree 都清掉'
else
  printf 'FAIL 整支跑完\n%s\n' "$out" >&2
  exit 1
fi

if out=$(compare fail); then
  printf 'FAIL 測試沒全過要停下來\n%s\n' "$out" >&2
  exit 1
fi
if printf '%s\n' "$out" | grep -q '^|' || ! clean; then
  printf 'FAIL 測試沒全過時不印表、要清乾淨\n%s\n' "$out" >&2
  exit 1
fi
echo 'ok   測試沒全過就停下來，不印表'

out=$(compare interrupt) && status=0 || status=$?
if [ "$status" -ne 130 ] || [ "$(printf '%s\n' "$out" | grep -cE '^  (改前|改後)$')" -ne 1 ] || ! clean; then
  printf 'FAIL Ctrl+C 要停在改前那次（結束碼 %s）\n%s\n' "$status" "$out" >&2
  exit 1
fi
echo 'ok   Ctrl+C 停在改前那次'

# 拿著鎖的程序已經不在：接手。
mkdir "$lock"
sh -c 'echo "$$ 已經結束的量測" > "$1/owner"' _ "$lock"
if out=$(compare ok) && printf '%s\n' "$out" | grep -q '接手它的鎖' && clean; then
  echo 'ok   接手已經不在的程序留下的鎖'
else
  printf 'FAIL 接手失效的鎖\n%s\n' "$out" >&2
  exit 1
fi
