#!/usr/bin/env bash
# 只模擬 ADB 和 Maestro，檢查失敗能否傳回發版流程。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH"
cat >"$tmp/adb" <<'ADB'
#!/usr/bin/env bash
case "$*" in
  'shell ls '*)
    case "$CASE" in
      offline) echo 'device offline' >&2; exit 1 ;;
      crash) printf 'note.txt\r\ncrash-01.log\r\n' ;;
      clean) printf 'crash-notes.txt\r\n' ;;
    esac ;;
  'pull '*) echo "$2" >> "$3/pulled" ;;
  'install -r '*) [[ $CASE != install ]] ;;
esac
ADB
cat >"$tmp/maestro" <<'MAESTRO'
#!/usr/bin/env bash
case "$2" in
  */bookshelf.yaml) [[ $CASE != upgrade ]] ;;
  */smoke.yaml) [[ $CASE != action ]] ;;
  *) exit 1 ;;
esac
MAESTRO
chmod +x "$tmp/adb" "$tmp/maestro"
for CASE in empty offline crash clean action install upgrade updated; do
  export CASE
  code=0
  args=(new.apk "$tmp/$CASE")
  if [[ $CASE == upgrade || $CASE == updated ]]; then args+=(previous.apk); fi
  bash "$root/tool/android_smoke.sh" "${args[@]}" >"$tmp/$CASE.log" 2>&1 || code=$?
  echo "$CASE exit=$code"
  case "$CASE" in
    empty|clean|updated) [[ $code == 0 ]]; grep -q '沒有崩潰日誌' "$tmp/$CASE.log" ;;
    offline) [[ $code != 0 ]]; ! grep -q '沒有崩潰日誌' "$tmp/$CASE.log" || exit 1 ;;
    crash) [[ $code != 0 ]]; grep -q 'crash-01.log' "$tmp/$CASE/pulled" ;;
    *) [[ $code != 0 ]] ;;
  esac
done
