# 合併

收尾到 PR 的 CI 通過後，照 `plan` 技能第 5 步「收尾合併」，夜讀另外照這些。為什麼見 ADR 0049。

1. `git fetch`，列出這條分支開出之後 `beta` 多的 App 改動：`git log --oneline $(git merge-base HEAD origin/beta)..origin/beta -- lib android ios assets third_party pubspec.yaml`。沒有就跳到第 4 步。
2. 有的話，先確認工作區乾淨，再於 worktree 執行 `git merge --no-commit --no-ff origin/beta` 試併（不動分支指針），跑 `flutter analyze` 與這條分支、那幾個 PR 改到的測試檔。有衝突就解。
3. 那幾個 PR 裡有改到和這條分支同一個模組的（前四層路徑相同，例如 `lib/features/reader/text_view`），用 `delegate` 的 `review` 角色交給 Codex 審相容性，只看合在一起才壞的、不重審這條分支本身：交代檔列出那幾個 PR 與這條分支，照四象限核對，這條分支的程式在它們的新行為下還對不對，它們的程式有沒有依賴這條分支改掉或改了含義的東西。核對屬實的照 `review` 的分法只修常見的，罕見的在 PR 說明寫一句；修完不再審。
   第 2、3 步有改程式或解了衝突，就完成合併提交、推上去、等 CI（T3 監看），喚起後回到第 1 步。沒改程式也沒衝突就 `git merge --abort` 還原工作區，接第 4 步。
4. 再 `git fetch` 一次：`origin/beta` 在第 1 步之後又動過，回到第 1 步。沒動就確認 `gh pr checks <PR>` 裡 `Beta state` 通過（沒過照它印的檔案與行號在分支上改、推、等），再 `gh pr merge <PR> --squash --match-head-commit <分支頭>`，標題與說明取 PR 的，GitHub 自動刪遠端分支。不加 `--admin`：它會繞過必過檢查。
5. 等合併提交上的 `Beta state` 跑完（`gh run list --workflow beta-state.yml --commit <合併提交> -L 1` 找到那次，`gh run watch <run> --exit-status` 前景等，約 30 秒）：推上 `beta` 時會帶這條分支名再查一次 `PLAN.md`，抓得到 PR 檢查之後才在 `beta` 登記的那一行。沒過就照它印的行號直接在 `beta` 改 `PLAN.md` 推上。
6. `unwatch_pull_request`、刪 worktree 與本機分支。不發測試版，測試版等使用者說（`docs/agents/release.md`）。
7. 回報合了什麼；第 1 步有別的 App 改動時，寫出這條和哪幾個 PR 一起進了 `beta`、相容性審查看了什麼、結果如何。
