#!/bin/sh
# 手動執行時讀工作區，推送與 CI 傳入要驗證的提交。
set -eu
dir=docs/adr
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ "$#" -eq 0 ]; then
  git -C "$dir" -c core.quotePath=false ls-files --cached --others --exclude-standard >"$tmp/paths"
  while IFS= read -r path; do
    if [ -f "$dir/$path" ]; then printf '%s\n' "$path"; fi
  done <"$tmp/paths" >"$tmp/files"
  cp "$dir/README.md" "$tmp/index"
else
  git -c core.quotePath=false ls-tree -r --name-only "$1:$dir" >"$tmp/files"
  git show "$1:$dir/README.md" >"$tmp/index"
fi

awk -F'|' '
function error(message) { print "adr-index: " message; failed=1 }
FILENAME == ARGV[1] {
  if ($0 == "README.md") next
  if ($0 !~ /^[0-9][0-9][0-9][0-9]-[^/]+\.md$/) {
    error("檔名應為 NNNN-標題.md：" $0)
    next
  }
  id=substr($0,1,4)
  if (id in ids) error("編號重複：" ids[id] " 與 " $0)
  ids[id]=$0
  files[$0]="[" id "](" $0 ")"
  valid[files[$0]]=1
  next
}
{
  sub(/\r$/, "")
  row=$0
  while (match(row, /\]\([0-9][0-9][0-9][0-9]-[^)]*\.md\)/)) {
    name=substr(row,RSTART+2,RLENGTH-3)
    if (!(name in files)) error("索引連到不存在的 " name)
    row=substr(row,RSTART+RLENGTH)
  }
}
/^[[:space:]]*\|[[:space:]]*\[/ {
  name=$2
  sub(/^[[:space:]]*/, "", name)
  sub(/[[:space:]]*$/, "", name)
  if (!(name in valid)) error("索引編號或連結錯誤：" name)
  if (listed[name]++) error("索引重複：" name)
}
END {
  for (file in files)
    if (!(files[file] in listed))
      error("索引未正確列出 " file)
  exit failed
}' "$tmp/files" "$tmp/index"
