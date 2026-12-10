PLAN.md「找卡頓」（分支 test/find-hitches）

- [x] 1. 手機紀錄取對每一幀換上螢幕的時刻，並對回主執行緒、繪製執行緒的那一幀（`trace_common.py` 的 `shown`、`frame_map`；`hitches.py` 改看螢幕上的間隔）
- [x] 2. 定間隔長多少才算卡：8.3ms 以上都列，2 拍以上明顯、1 拍輕微（ADR 0096）
- [ ] 3. 手機與電腦上找卡一下的地方，照 ADR 0096 回報（`d-toc` 14930ms 那處還找不到原因）
