#!/bin/sh
set -eu
check="$PWD/tool/adr_index.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q
mkdir -p docs/adr
index=docs/adr/README.md
fail=0
expect() {
  want=$1 label=$2
  shift 2
  if sh "$check" "$@" >result 2>&1; then got=pass; else got=reject; fi
  if [ "$got" != "$want" ]; then
    echo "FAIL $label"
    cat result
    fail=1
  else echo "ok $label"; fi
}
expect reject 缺索引
touch docs/adr/0001-a.md
echo '| [0001](0001-a.md) | A |' >"$index"
expect pass 正常
git add docs
git -c user.name=test -c user.email=test@example.org commit -qm initial
for link in '[0002](0001-a.md)' '[0002](002-b.md)' '[0001](0001-a.md)'; do
  echo "| $link | B |" >>"$index"
  expect reject "多餘列 $link"
  git restore "$index"
done
for name in 001-x.md 0001-.md 00001-x.md 0001-b.md; do
  touch "docs/adr/$name"
  echo "| [0001]($name) | B |" >>"$index"
  expect reject "$name"
  git restore "$index"
  rm "docs/adr/$name"
done
echo '| [0002](0002-b.md) | B |' >>"$index"
expect reject 失效連結
echo '| [0002](0001-a.md) | A |' >"$index"
expect reject 編號錯置
: >"$index"
expect reject 缺項
expect pass 工作區漏列但提交正確 HEAD
git -c user.name=test -c user.email=test@example.org commit -qam broken
git restore --source=HEAD^ "$index"
expect reject 工作區修好但提交漏列 HEAD
exit "$fail"
