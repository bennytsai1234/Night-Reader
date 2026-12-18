#!/usr/bin/env bash
set -eu
script="$(cd "$(dirname "$0")" && pwd)/skill_refs.sh"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
cd "$tmp"
git init -q
echo '`sample` 技能' > AGENTS.md
git add AGENTS.md
for root in "$HOME/skills" "$HOME/.codex/skills" "$HOME/.claude/skills"; do
  mkdir -p "$root/sample"
  touch "$root/sample/SKILL.md"
  sh "$script"
  mv "$root/sample/SKILL.md" "$root/sample/hidden"
  if sh "$script" >log; then echo "漏報 $root"; exit 1; fi
  grep -q 'AGENTS.md:1 找不到「sample」' log
done
for root in .claude/skills .codex/skills; do
  mkdir -p "$root/sample"
  touch "$root/sample/SKILL.md"
  sh "$script"
  mv "$root/sample/SKILL.md" "$root/sample/hidden"
done
echo '`/sample` 技能' > AGENTS.md
if sh "$script" >log; then exit 1; fi
grep -q 'AGENTS.md:1 找不到「sample」' log
touch "$HOME/skills/sample/SKILL.md"
sh "$script"
echo 'ok 本機與專案技能來源、缺失回報'
