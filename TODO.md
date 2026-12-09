PLAN.md「動畫的路線（乙）」第 1～4 條（分支 feat/animation-rhythm）

- [x] 1. 改目標文件：ADR 0023、0036、0037、DESIGN.md 原則 1、GLOSSARY「掉幀」（主對話已驗收）
- [x] 2. 節奏盤點：docs/design/rhythm.md（六類，主對話每類抽核 3 個以上數字）
- [x] 3. 統一節奏：rhythm.md「統一節奏」＋ ADR 0095（只改面板、捲動兩類；其餘不改，理由在 ADR）
- [x] 4. 照節奏改程式，一類一個提交（量測表、儀表板淺深各一）
  - [x] 面板（儀表板 .local/night/animation/panel-{light,dark}.html）
  - [x] 捲動（儀表板 .local/night/animation/scroll-{light,dark}.html）
- [x] 動畫中不回收記憶體的兩個時間搬進節奏表、手指拖著也算畫面在動（2026-12-09 加）
- [ ] 5. 開 PR、CI 通過（不合併）；release APK 放固定路徑
- [ ] 6. 早上看的總覽 HTML

- 已有：FRAME_THEME=dark 讓量幀與錄影用深色跑（3a4f3f0a）
