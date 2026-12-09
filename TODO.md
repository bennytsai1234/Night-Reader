PLAN.md 第 5 項「找卡頓」：先把量法寫定，電腦上限 8ms 不換算（分支 test/frame-limit-8ms）

- [ ] 量測工具：上限 8ms，拿掉排版切片折算與回收記憶體換算到手機（執行工在 test/frame-limit-8ms-tools 做，驗收後併進來）
- [x] 文件：ADR 0029、0036、0037、0096，docs/adr/README.md，docs/agents/main-thread.md，GLOSSARY.md「幀預算」，CODING_STANDARDS.md，.claude/skills/animation-dashboard/SKILL.md
- [ ] 快測，實跑一段幀預算看新摘要
- [ ] PR、CI、合併；合併後把 beta 併進 feat/animation-rhythm（兩邊都改了 ADR 0029、0036、0037、README、main-thread.md、CODING_STANDARDS.md、GLOSSARY.md，照新量法解衝突）
- [ ] 收尾：PLAN.md 第 5 項拿掉「先把量法寫定…」那句，刪 TODO.md 與分支
