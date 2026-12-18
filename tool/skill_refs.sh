#!/bin/sh
# 推送前檢查文件引用的本機及專案技能。沒有安裝技能的環境略過。
if [ ! -d "$HOME/skills" ] && [ ! -d "$HOME/.codex/skills" ] && [ ! -d "$HOME/.claude/skills" ]; then
  echo "skill-refs: 沒有本機技能目錄，略過。"
  exit 0
fi

if [ "$#" -gt 0 ]; then
  # 暫存索引讓文件與專案技能讀取同一份提交，不動使用者的暫存區。
  tmp=$(mktemp -d) || exit 2
  trap 'rm -rf "$tmp"' EXIT
  export GIT_INDEX_FILE="$tmp/index"
  git read-tree "$1" || exit 2
  set -- --cached
fi
mode=${1:-}

has_skill() {
  for root in .codex/skills .claude/skills; do
    if [ "$mode" = --cached ]; then
      git ls-files --error-unmatch -- "$root/$1/SKILL.md" >/dev/null 2>&1 && return 0
    elif [ -f "$root/$1/SKILL.md" ]; then return 0; fi
  done
  for root in "$HOME/skills" "$HOME/.codex/skills" "$HOME/.claude/skills"; do
    if [ -f "$root/$1/SKILL.md" ]; then return 0; fi
  done
  return 1
}

matches=$(git grep "$@" -n -o -E '`/?[a-z0-9-]+` ?技能' -- '*.md') || { [ "$?" -eq 1 ] && exit 0; exit 2; }
missing=$(printf '%s\n' "$matches" | while IFS=: read -r file line match; do
  name=$(printf '%s' "$match" | sed -E 's|^`/?([a-z0-9-]+)`.*|\1|')
  if ! has_skill "$name"; then
    printf 'skill-refs: %s:%s 找不到「%s」技能\n' "$file" "$line" "$name"
  fi
done)
if [ -n "$missing" ]; then
  printf '%s\n' "$missing"
  exit 1
fi
