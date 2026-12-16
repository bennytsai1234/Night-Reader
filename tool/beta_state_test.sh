#!/bin/sh
# tool/beta_state.sh 的測試：在暫存的 Git repo 裡模擬各種提交，手動跑。
# 執行：sh tool/beta_state_test.sh
set -eu

tool="$(cd "$(dirname "$0")" && pwd)/beta_state.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1" >&2
  failures=$((failures + 1))
}

repo="$work/repo"
git init -q "$repo"
g() { git -C "$repo" -c user.name=test -c user.email=test@example.com "$@"; }

# commit <路徑=內容>…：寫入檔案後提交，內容為「-」時刪掉那個檔，印出新提交的 SHA。
commit() {
  for pair in "$@"; do
    path=${pair%%=*}
    if [ "${pair#*=}" = - ]; then
      rm -f "$repo/$path"
    else
      mkdir -p "$repo/$(dirname "$path")"
      printf '%s\n' "${pair#*=}" >"$repo/$path"
    fi
  done
  g add -A
  g commit -q --allow-empty -m test
  g rev-parse HEAD
}

check() { (cd "$repo" && sh "$tool" "$@"); }

# expect <名稱> <預期結束碼> <預期輸出含有的字（空字串表示不檢查）> <參數…>
expect() {
  name=$1 code=$2 want=$3
  shift 3
  actual=0
  out=$(check "$@" 2>&1) || actual=$?
  if [ "$actual" -eq "$code" ] && { [ -z "$want" ] || printf '%s\n' "$out" | grep -qF -- "$want"; }; then
    pass "$name"
  else
    fail "$name"
    printf '  結束碼 %s（預期 %s），輸出：\n%s\n' "$actual" "$code" "$out" >&2
  fi
}

plan='# 往後要做的事

- **發布 0.4.5 正式版**（主線）：照發版流程發 v0.4.5。
- **提示改版**（分支 `fix/notice-light-tap`、`fix/alert-two-buttons`）：淺色提示。
- **設計語言盤點**（交接分支 `wip/design-audit-handoff`，照它的 HANDOFF.md 重拍）：看板。'

clean=$(commit "PLAN.md=$plan" "lib/main.dart=v1")
expect '乾淨的提交通過' 0 '' "$clean"
expect '預設檢查 HEAD' 0 ''
expect '別的分支名不擋' 0 '' "$clean" fix/other
expect '只是開頭相同的分支名不擋' 0 '' "$clean" fix/notice-light
expect '只是結尾相同的分支名不擋' 0 '' "$clean" notice-light-tap
expect '提到 HANDOFF.md 這個字不擋' 0 '' "$clean" wip/design
expect '登記的分支擋下並印行號' 1 'PLAN.md 第 4 行還登記著 fix/notice-light-tap' "$clean" fix/notice-light-tap
expect '同一行的第二條分支也擋' 1 '第 4 行' "$clean" fix/alert-two-buttons
expect '逗號前的分支也擋' 1 '第 5 行' "$clean" wip/design-audit-handoff

kept=$(commit "PLAN.md=$(printf '%s\n' "$plan" | sed 's/`fix\/notice-light-tap`、//')")
expect '多條分支的一行只拿掉這條的名字就通過' 0 '' "$kept" fix/notice-light-tap

sentence=$(commit "PLAN.md=- 照分支 fix/a.完成。
- 分支 fix/b.c 還在做。")
expect '分支名後面接句點也擋' 1 '第 1 行' "$sentence" fix/a
expect '分支名後面接「.」與字母時不算' 0 '' "$sentence" fix/b
expect '中文緊接分支名也擋' 1 '第 1 行' "$(commit 'PLAN.md=- 分支fix/x做完')" fix/x
expect '第一次出現不算時往後找' 1 '第 1 行' "$(commit 'PLAN.md=- aa-x aa')" aa

beta=$(commit "PLAN.md=$plan
- **0.4.5**：最新測試版 beta.160（12/16）。
- 審查已發 v0.4.6-beta.3。")
expect '寫死測試版號擋下並印每一行' 1 'PLAN.md 第 6、7 行寫了測試版號' "$beta"
expect '`beta` 分支這種寫法不擋' 0 '' "$(commit 'PLAN.md=- 推上 `beta`，beta 分支。')"

handoff=$(commit 'PLAN.md=-' 'HANDOFF.md=交接')
expect '根目錄的 HANDOFF.md 擋下' 1 '根目錄有 HANDOFF.md' "$handoff"
expect '沒有 PLAN.md 也照查交接檔' 1 'HANDOFF.md' "$handoff" fix/x
todo=$(commit 'HANDOFF.md=-' 'TODO.md=- 步驟')
expect '根目錄的 TODO.md 擋下' 1 '根目錄有 TODO.md' "$todo"
nested=$(commit 'TODO.md=-' 'docs/TODO.md=x' 'docs/HANDOFF.md=x')
expect '子資料夾裡的同名檔不擋' 0 '' "$nested"

# 讀的是提交，不是工作區。
printf '交接\n' >"$repo/HANDOFF.md"
expect '工作區多出的檔案不算' 0 '' "$nested"
rm "$repo/HANDOFF.md"
expect '檢查指定的舊提交' 1 'TODO.md' "$todo"

expect '本機沒有的提交回 2' 2 '先 git fetch' 1234567890123456789012345678901234567890
expect '參數太多回 2' 2 '用法' a b c

if [ "$failures" -gt 0 ]; then
  printf '%s 項失敗\n' "$failures" >&2
  exit 1
fi
echo '全部通過'
