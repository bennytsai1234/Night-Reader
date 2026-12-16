#!/bin/sh
# 檢查一個要進 beta 的提交（PR 的合併結果、推上 beta 的提交、要發布的提交）整份內容的主線狀態：
#   - 根目錄沒有 HANDOFF.md、TODO.md：交接與分支上的步驟只寫在分支上，合併前刪掉。
#   - PLAN.md 不寫死測試版號（beta.<數字>）：最新版本看 GitHub Releases。
#   - 給了 PR 的 head 分支名時，PLAN.md 不再出現那個分支名：收尾在同一個 PR 裡刪掉登記的
#     那一行，或改成剩下的工作並拿掉分支名。
# 推送前的 hook、beta-state.yml 與 android-release.yml 都跑這支，見 ADR 0049。
#
#   sh tool/beta_state.sh [<提交>] [<PR head 分支名>]
# 提交預設 HEAD，讀的是提交裡的內容，不看工作區。
# 結束碼：0 通過，1 沒過（印出要改的檔案與行號），2 參數錯或讀不到提交。
# 測試：sh tool/beta_state_test.sh
set -eu

[ $# -le 2 ] || { echo "用法：sh tool/beta_state.sh [<提交>] [<PR head 分支名>]" >&2; exit 2; }
commit=${1:-HEAD}
branch=${2:-}

if ! git rev-parse --verify --quiet "$commit^{commit}" >/dev/null; then
  echo "beta-state: 本機沒有提交 $commit，先 git fetch 再試。" >&2
  exit 2
fi

# 一行一個行號，接成「3、5」。
line_list() { paste -sd' ' - | sed 's/ /、/g'; }

status=0
for name in HANDOFF.md TODO.md; do
  if git cat-file -e "$commit:$name" 2>/dev/null; then
    echo "beta-state: 根目錄有 $name，交接與分支步驟只留在分支上，進 beta 前刪掉。"
    status=1
  fi
done

if git cat-file -e "$commit:PLAN.md" 2>/dev/null; then
  plan=$(git show "$commit:PLAN.md")
  versions=$(printf '%s\n' "$plan" | grep -nE 'beta\.[0-9]+' | cut -d: -f1 | line_list) || true
  if [ -n "$versions" ]; then
    echo "beta-state: PLAN.md 第 $versions 行寫了測試版號（beta.<數字>），拿掉，最新版本看 GitHub Releases。"
    status=1
  fi
  if [ -n "$branch" ]; then
    # 固定字串比對，前後不能接分支名會用的字元：fix/a 不算出現在 fix/a-b 裡；結尾的「.」
    # 後面沒接字母數字時當成句點。
    lines=$(printf '%s\n' "$plan" | BRANCH=$branch LC_ALL=C awk '
      function namechar(c) { return c ~ /[[:alnum:]_\/-]/ }
      {
        want = ENVIRON["BRANCH"]; n = length(want); start = 0
        while ((i = index(substr($0, start + 1), want)) > 0) {
          at = start + i
          before = at > 1 ? substr($0, at - 1, 1) : ""
          after = substr($0, at + n, 1)
          if (!namechar(before) && before != "." &&
              !namechar(after) && !(after == "." && namechar(substr($0, at + n + 1, 1)))) {
            print NR
            break
          }
          start = at
        }
      }' | line_list)
    if [ -n "$lines" ]; then
      echo "beta-state: PLAN.md 第 $lines 行還登記著 $branch；在這個 PR 裡刪掉那一行，或改成剩下的工作並拿掉分支名。"
      status=1
    fi
  fi
fi

exit $status
