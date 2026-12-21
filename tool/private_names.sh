# 私人名單：真實書源、平台、書名這類不能出現在公開倉庫與更新說明的名稱，一行一個。
# 名單本身也不能公開，所以不進倉庫：CI 從機密 PRIVATE_NAME_LIST 讀，本機從主資料夾的
# .local/neutral/names.txt 讀（PRIVATE_NAME_FILE 可指定別的檔，測試用）。
# tool/changelog.sh 與 tool/host_scan.sh 用 `. tool/private_names.sh` 載入。
#
#   private_names <輸出檔>
#     名單寫進輸出檔（去掉 CR 與空行；空行會讓 grep -F 每行都命中）。拿到名單結束碼 0，
#     拿不到 1。
#   private_names_missing <工具名>
#     拿不到名單時呼叫：PRIVATE_NAME_REQUIRED=1（發版、同 repo 的 PR 與 beta 推送）印錯誤、
#     結束碼 1；其他情況（fork PR、本機沒有名單）印警告、結束碼 0，呼叫的地方略過比對。

private_names() {
  if [ -n "${PRIVATE_NAME_LIST:-}" ]; then
    printf '%s\n' "$PRIVATE_NAME_LIST"
  else
    names_file=${PRIVATE_NAME_FILE:-}
    if [ -z "$names_file" ] && common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
      names_file="$(dirname "$common")/.local/neutral/names.txt"
    fi
    if [ -n "$names_file" ] && [ -f "$names_file" ]; then cat "$names_file"; fi
  fi | tr -d '\r' | { grep -v '^[[:space:]]*$' || true; } >"$1"
  [ -s "$1" ]
}

private_names_missing() {
  if [ "${PRIVATE_NAME_REQUIRED:-}" = 1 ]; then
    echo "$1: 拿不到私人名單（機密 PRIVATE_NAME_LIST），不能略過具名檢查。" >&2
    return 1
  fi
  echo "$1: 警告：拿不到私人名單（機密 PRIVATE_NAME_LIST 或主資料夾 .local/neutral/names.txt），略過具名檢查。" >&2
}
