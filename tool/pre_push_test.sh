#!/usr/bin/env bash
# 用模擬的推送清單檢查提交，不接觸遠端。
set -euo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" PATH="$tmp/bin:$PATH" LOG="$tmp/log"
mkdir -p "$HOME/skills" "$tmp/bin" "$tmp/repo/tool"
cd "$tmp/repo"
git init -q
cp "$root/tool/skill_refs.sh" tool/
for script in adr_index beta_state; do echo 'exit 0' >"tool/$script.sh"; done
# 網域掃描的替身：推的提交裡 code 有 leak 就失敗。
echo '! git show "$1:code" | grep -q leak' >tool/host_scan.sh
cat >"$tmp/bin/flutter" <<'SH'
#!/bin/sh
if [ "$1" = analyze ]; then
  cat code >>"$LOG"
  grep -q '^good' code
fi
SH
printf '#!/bin/sh\ncat code >>"$LOG"\n' >"$tmp/bin/dart"
chmod +x "$tmp/bin/"*
save() {
  git add -A
  git -c user.name=test -c user.email=test@example.org commit -qm test
  git rev-parse HEAD
}
push_checks() {
  for sha in "$@"; do echo "local $sha refs/heads/example 0000"; done |
    sh "$root/.githooks/pre-push"
}
echo good >code
base=$(save)
git update-ref refs/remotes/origin/beta "$base"
echo '`example` 技能' >AGENTS.md
missing=$(save)
mkdir -p .claude/skills/example
touch .claude/skills/example/SKILL.md
if push_checks "$missing"; then echo '漏查提交內的技能'; exit 1; fi
docs=$(save)
rm .claude/skills/example/SKILL.md
push_checks "$docs" 0000 "$base"
[[ ! -e $LOG ]]
git restore .
echo bad >code
bad=$(save)
echo good2 >code
second=$(save)
if push_checks "$second" "$bad"; then echo '漏查其他分支'; exit 1; fi
echo bad >code
: >"$LOG"
push_checks "$second" "$second"
[[ $(cat "$LOG") == $'good2\ngood2' ]]
grep -qx bad code
export REAL_GIT="$(command -v git)"
cat >"$tmp/bin/git" <<'SH'
#!/bin/sh
if [ "$1" = status ]; then exit 128; fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$tmp/bin/git"
push_checks "$second"
grep -qx bad code
rm "$tmp/bin/git"
git restore .
echo 'good leak' >code
leak=$(save)
if push_checks "$leak"; then echo '漏查網域掃描'; exit 1; fi
echo 'ok   依提交檢查技能、網域與程式，保留工作區，略過純文件的分析、刪除與重複版本'
