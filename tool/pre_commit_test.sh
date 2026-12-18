#!/usr/bin/env bash
set -euo pipefail
hook=$(cd "$(dirname "$0")/.." && pwd)/.githooks/pre-commit
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
good='void main() {}'
bad='void main( ){}'
reject() {
  if "$hook" >log 2>&1; then echo '漏報暫存檔'; exit 1; fi
  grep -q 'dart format' log
}
for name in 'a b.dart' 'a"b.dart' $'a\tb.dart' $'a\nb.dart' '-x.dart'; do
  echo "$bad" >"$name"
  git add -- "$name"
  reject
  echo "$good" >"$name"
  git add -- "$name"
  "$hook"
  git rm -qf -- "$name"
done
if ln -s target type.dart 2>/dev/null; then
  git add type.dart
  git config core.symlinks false
  "$hook"
  git config core.symlinks true
  git -c user.name=test -c user.email=test@example.org commit -qm link
  rm type.dart
  echo "$bad" >type.dart
  git add type.dart
  reject
  git rm -qf type.dart
fi
echo "$bad" >a.dart
git add a.dart
git update-index --assume-unchanged a.dart
echo "$good" >a.dart
reject
grep -q 'git diff --cached' log
if grep -q 'dart format ./a.dart' log; then exit 1; fi
git update-index --no-assume-unchanged a.dart
git add a.dart
echo "$bad" >a.dart
"$hook"
echo 'invalid {' >a.dart
git add a.dart
reject
echo 'broken' >index
if GIT_INDEX_FILE="$tmp/index" "$hook" >log 2>&1; then exit 1; fi
echo 'ok 特殊檔名、部分暫存、解析失敗與無法讀取的索引'

# 批次及部分暫存都不能把 Git 的環境帶進 SDK。
mkdir bin
cat >bin/dart <<'SH'
#!/bin/sh
[ -z "${GIT_DIR:-}${GIT_INDEX_FILE:-}${GIT_WORK_TREE:-}${GIT_COMMON_DIR:-}${GIT_PREFIX:-}" ] || exit 1
echo "$*" >> calls
SH
chmod +x bin/dart
for n in {1..51}; do echo "$good" >"batch$n.dart"; done
git add batch*.dart
echo "$good" >a.dart
echo invalid >skip.g.dart
git add skip.g.dart
GIT_DIR=.git GIT_INDEX_FILE=.git/index PATH="$tmp/bin:$PATH" "$hook"
[[ $(wc -l <calls) -eq 3 ]]
grep -q -- '--stdin-name ./a.dart' calls
if grep -q 'skip.g.dart' calls; then exit 1; fi
echo 'ok 批次分組、產生檔排除及 SDK 環境隔離'
