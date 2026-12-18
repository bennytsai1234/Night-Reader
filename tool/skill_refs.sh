#!/bin/sh
# 推送前檢查文件引用的本機及專案技能。沒有安裝技能的環境略過。
if [ ! -d "$HOME/skills" ] && [ ! -d "$HOME/.codex/skills" ] && [ ! -d "$HOME/.claude/skills" ]; then
  echo "skill-refs: 沒有本機技能目錄，略過。"
  exit 0
fi

has_skill() {
  for root in .codex/skills .claude/skills "$HOME/skills" "$HOME/.codex/skills" "$HOME/.claude/skills"; do
    if [ -f "$root/$1/SKILL.md" ]; then return 0; fi
  done
  return 1
}

missing=$(git grep -n -o -E '`/?[a-z0-9-]+` ?技能' -- '*.md' | while IFS=: read -r file line match; do
  name=$(printf '%s' "$match" | sed -E 's|^`/?([a-z0-9-]+)`.*|\1|')
  if ! has_skill "$name"; then
    printf 'skill-refs: %s:%s 找不到「%s」技能\n' "$file" "$line" "$name"
  fi
done)
if [ -n "$missing" ]; then
  printf '%s\n' "$missing"
  exit 1
fi
