# Issue tracker：GitHub

這個 repo 的 issue 與規格放在 GitHub Issues，一律用 `gh` CLI 操作。

## 慣例

- **開 issue**：`gh issue create --title "..." --body "..."`；多行內文用 heredoc。
- **讀 issue**：`gh issue view <number> --comments`；要過濾留言或取標籤，用 `gh` 內建的 `--json comments,labels --jq`（家裡那台沒有 `jq`）。
- **列 issue**：`gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'`，視需要加 `--label` 與 `--state`。
- **設為父 issue 的子 issue**：`gh issue create --parent <parent> ...`，或事後 `gh issue edit <parent> --add-sub-issue <child>`（`gh` 2.94 以上）。較舊的 `gh`：`gh api --method POST repos/<owner>/<repo>/issues/<parent>/sub_issues -F sub_issue_id=<child-db-id>`（`child-db-id` 用 `gh api repos/<owner>/<repo>/issues/<child> --jq .id` 取得）。不支援 sub-issue 時，在子 issue 內文開頭寫 `Part of #<parent>`。
- **留言**：`gh issue comment <number> --body "..."`
- **加／移除標籤**：`gh issue edit <number> --add-label "..."`／`--remove-label "..."`
- **關閉**：`gh issue close <number> --comment "..."`

repo 由 `git remote -v` 推得；在 clone 內執行 `gh` 會自動判斷。

## Pull request 與編號區分

本 repo 不將外部 PR 當作 issue triage 來源。GitHub 的 issue 與 PR 共用編號，單獨的 `#42` 可能是兩者之一：先試 `gh pr view 42`，不是再用 `gh issue view 42`。

## 技能說「發布到 issue tracker」時

開一個 GitHub issue。

## 技能說「取得相關工作票」時

執行 `gh issue view <number> --comments`。

## Triage 標籤

本 repo 的 GitHub Issues 使用以下五個 triage 標籤：

| 標籤 | 意思 |
| ---- | ---- |
| `needs-triage` | 維護者需要評估這個 issue |
| `needs-info` | 等回報者補充資訊 |
| `ready-for-agent` | 規格完整，可交給獨立代理處理 |
| `ready-for-human` | 需要人來實作 |
| `wontfix` | 不會處理 |
