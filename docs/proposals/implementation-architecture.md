# 夜讀全量实施技術架構方案

日期：2026-12-09　狀態：已定案（owner 授權一次性做完，待決項照建議值拍板）
基線：`beta` @ `7c456efc`（含 P0 底座　ADR 0097）
範圍：搜書（圖片＋文本）、AI Agent P1／P2／P3、動畫路線乙、掉幀、骨架呼吸。

> 本文是「怎麼做」的技術藍圖，寫進倉庫隨程式走。給 owner 的簡體交接報告另放在
> `~/.orca/bots/w/plans/`。所有待決項已拍板，之下不再逐一確認。

---

## 0. 決策拍板（一次定死，不再回頭）

### 0.1 AI Agent D1–D7（`docs/proposals/ai-agent.md`）

| 編號 | 決定 | 依據 |
|---|---|---|
| D1 寫入確認 | 每次（或每批）一張確認卡；不做全部自動 | 方案建議；硬邊界第 3 條 |
| D2 對話保存 | 本機 30 天、不同步、不進備份、可手動刪 | ADR 0097 已定案 |
| D3 輪數 | 對話 24 輪、技能任務 36 輪，另有工具呼叫與輸出字數上限 | ADR 0097 已定案 |
| D4 搜尋範圍 | 先沿用搜尋頁範圍；要全部書源須在對話明說並再確認一次 | 方案建議 |
| D5 模型 | 沿用「找書模型」，不新增設定欄 | 方案建議 |
| D6 閱讀器按鈕 | 點一下才出現、與閱讀選單同列、3 秒或開始捲動後淡出；不做拖動 | 方案建議；候選圖返工點 |
| D7 長任務 | P1 只在前台；P2 批量寫入沿用現有背景工作，不加第五件 | 方案建議；硬邊界第 6 條 |

### 0.2 搜書五項（`docs/proposals/image-book-search.md`）

| 項目 | 決定 |
|---|---|
| 文本入口 | 同一面板內的「貼上文字」，最省地方 |
| 「可能是書名」 | 照樣列出、預設不勾選、灰底提示，由讀者在確認頁決定 |
| 背景工作 | 做可暫停／繼續的背景工作（通知欄「搜書 3/10」），接 `BackgroundWork`，不上限降到 3–5 本 |
| 上限 | 抽 50 本、一次搜 30 本；全局 24 個書源並發、每本 8 秒硬預算、單源 1.5–4 秒逾時、快源兩波分批、手動徹底搜 40 秒（ADR 0099） |
| 同名不同部 | 確認頁單獨列一行，不自動合併 |

### 0.3 動畫節奏（路線乙第 3 步）

照 ADR 0030 選最克制的一案：只在既有配色與元件上統一「時長／曲線／等待語義」，
不引入新視覺風格，因此**不另畫候選圖**（屬「沿用現有元件與配色的小畫面或微調」）。
節奏基線見 §5.2。

### 0.4 視覺邊界

本輪所有畫面改動沿用 `DESIGN.md` 既有配色與 `lib/shared/widgets/` 既有元件；
浮動按鈕與 Agent 頁照已畫好的 8 張候選圖（`docs/proposals/ai-agent/`）定稿，
閱讀器那張按 D6 修正為「與閱讀選單同列」。不新增配色。

---

## 1. 分層架構（P0 之上長出什麼）

```
lib/core/ai_agent/              ← P0 已有：tool_registry / conversation
  ├─ tool_registry.dart          （既有，只讀/寫入分類、命名空間）
  ├─ conversation.dart           （既有，本機保存 + 對話預算）
  ├─ agent_tools.dart     [新]   各技能的只讀工具組（指向既有 ai_find 工具）
  ├─ write_tools.dart     [新]   寫入工具定義 + 確認卡資料
  ├─ confirmation.dart    [新]   確認卡模型（Preview → Execute）
  └─ skills.dart          [新]   技能 = 開場提示 + 工具組（P3）

lib/core/ai_extract/            [新]  搜書引擎（不碰書源引擎）
  ├─ title_extractor.dart       圖片/文本 → submit_titles → 書名清單
  ├─ image_preprocess.dart      EXIF 轉正、壓縮、長圖切段（isolate）
  ├─ title_normalizer.dart      簡繁/全半角/空格正規化 + 去重 + 同名不同部
  └─ text_segmenter.dart        超 2 萬字分段（按段落、不切句）

lib/features/search/image_find/ [新]
  ├─ image_find_page.dart       選圖/貼上 → 識別 → 確認 → 搜尋 → 結果（狀態機）
  ├─ title_confirm_sheet.dart   書名確認（可改/刪/加、灰底不確定、全選）
  └─ find_result_view.dart      結果卡片（已加入/需確認/沒找到）

lib/features/ai_agent/          [新]
  ├─ agent_page.dart            對話頁（串流、工具狀態、確認卡內嵌）
  ├─ agent_fab.dart             全 App 浮動按鈕 + 各畫面避让
  └─ agent_confirm_card.dart    寫入確認卡 UI

改既有：
  lib/features/search/widgets/search_app_bar.dart   加圖片入口（onImageFind）
  lib/features/search/search_page.dart              接 onImageFind
  lib/features/home/main_page.dart                  根層掛 FAB（Overlay 之上、modal 之下）
  lib/main.dart                                     根的 rootNavigatorKey 掛 FAB host
  lib/core/database/                                 books 加 no_auto_download 欄位（schema 24→25）
  lib/core/download/download_service.dart           decideShelfDownload 跳過標記書
  lib/core/ai_repair/agent_loop.dart                 只加「對話級預算」接點，不改既有機制
  PRIVACY.md + App 內隱私說明頁                       新增 AI Agent / 圖片與文字上傳章節
  docs/adr/0023,0036,0037 + DESIGN.md               動畫原則改寫（路線乙第 1 步）
```

**不碰**：書源引擎（`engine/`）、`.g.dart` 手改（改用 build_runner 重新產生）。

---

## 2. A｜搜書（圖片＋文本）技術設計

### 2.1 共用鏈路（`title_extractor.dart`）

一次模型請求加工具 `submit_titles`（`{titles:[{title, author?, confidence}], kind}`），
不讓模型自由輸出再解析。與 `AiChatClient` 的關係：直接用 P0 的 `AiMessage.user(..., images:)`
送圖；文本走純文字 `AiMessage.user`。模型名走既有「找書模型」設定（D5），不寫死。

- 圖片：用既有 `image_picker`（pubspec 已有）選圖，把它設成 `maxWidth/maxHeight`
  直接壓縮、並由 picker 自動做 EXIF 轉正，轉 base64 成一張 `AiImage`。
  **自評審修正**：原寫「在 isolate 解碼切段」不可行——`dart:ui` 的像素解碼只能在主
  isolate，isolate 裡沒有；而實測單圖 110 本 15.6 秒可讀完，切段只為壓延遲、非正確性
  必需。按 ADR 0030 選最克制：不切段、不自己解碼，直接用 picker 的壓縮；base64 編碼
  是純字串運算可進 `Isolate.run`。長圖延遲問題等真機實測再決定要不要做切段。
- 文本：`text_segmenter.dart` 超 2 萬字按段落切、不切斷句子；每段回的书名合併去重。
- 提示詞含方案 §三B 的四個示例（無書名號也要認）；每段要求 confidence ∈ {certain, likely, no}，
  `likely` 照回但由 UI 預設不勾。

### 2.2 書名正規化（`title_normalizer.dart`）

`normalize(title)`：OpenCC 轉簡 → 全角轉半角 → 去空格 → 小寫。去重鍵 =
`normalize(title) + '|' + normalize(author ?? '')`。
同名不同部（「（第 N 部）」尾綴）**保留尾綴**、在確認頁單獨列行，不合併。

### 2.3 狀態機（`image_find_page.dart`）

```
Input → Extracting → ConfirmTitles → Searching(全局 24 並發書源, 8s/本, 快源兩波) → Results → Done
         ↑取消        ↑可改/刪/加      ↑可隨時「結束」→ 已完成的仍陳列
```
- 沒找到可手動「徹底搜」（24 並發、單源 4 秒、總預算 40 秒、可停止），只跑該本還沒試過的書源。
- 不寫搜尋歷史、不寫快取（與 AI 找書一致）。
- 背景工作：Confirm 後把「待搜書名清單」交給 `BackgroundWork`，**沿用現有 AI 找書插槽、
  用 kind 區分**，不新增第五件（D7）；通知欄「搜書 3/10」。此處需先核對
  `lib/core/background_work/` 是否容許同一插槽帶不同 kind，不容許才就地擴充，
  但仍不新增插槽。

### 2.4 自動加入規則（`find_result_view.dart` 的判定函式，純函式便於 TDD）

五條全成立才自動加入：書名完全相等（正規化後）＋作者可對上（無作者時only同書名同類別唯一候選）
＋類別一致＋唯一代表（最新章節→最快→書源順序）＋未在書架（同書源網址或正規化書名+作者）。
其餘留「需確認」卡片由讀者挑，附「改書名重搜／看部分匹配」。

### 2.5 不自動下載（跨三層，最高風險）

1. 標記（**自評審後改用最克制做法**）：不新增 DB 欄位、不升 schema、不碰
   `.g.dart`。用 `books.variable` 既有 JSON 欄位記 `noAutoDownload=true`
   （`Book.putVariable('noAutoDownload', 'true')`）。`variable` 本就是 books 的欄位，
   隨現有同步／備份通道走、跨 isolate 隨 book 回傳，換手機不失效——完全滿足
   ADR 0095「標記隨同步備份走」。好處：零遷移風險、零 build_runner、向後相容。
   `_shelfDownloadNeed` 已持有 book，讀 `getVariable` 即可，不需新的 DAO 查詢。
2. `download_service.dart:decideShelfDownload` 與開 App／下拉刷新／檢查更新的補排路徑
   一律跳過 `noAutoDownload == true` 的書。
3. 這個欄位是 `books` 的欄位，隨現有 books 同步（§3.9 三方合併）與 Legado 備份 ZIP
   自動帶走，換手機不失效——不需要新的同步／備份通道。
4. 其他入口（書籍詳情、閱讀器、匯入、AI 找書）行為不變。

### 2.6 隱私（§6 一起做）

`PRIVACY.md` 與 App 內說明頁加：「圖片與貼上的文字會送到你設定的 AI 服務」；
圖片 base64 不進日誌（既有 `AiImage` 無 `toString`）、不進對話存檔的文字欄以外不進備份。

---

## 3. B/C/D｜AI Agent 技術設計

### 3.1 B－P1 只讀對話

- **工具組**（`agent_tools.dart`）：把 `aiFindTools` 七個只讀工具登記進既有
  `AiToolRegistry`（命名空間 `find`），加上 `repair` 的唯讀工具，
  導出給模型的名字照舊。`submit` 只交推薦、不改資料，算只讀。
- **迴圈**：直接用既有 `runAgent`，`AgentTask` 由 `agent_page.dart` 提供；
  對話輪數改讀 `AiConversationBudget.maxRounds`（24），其餘上限沿用 `AiAgentKnobs`。
  這是 P0 留的接點，不改 `agent_loop.dart` 的既有機制。
- **上下文**：根據讀者當下頁面／書自動帶 system 訊息（書名、目前章節），
  經 `AgentTask.redact` 出口遮秘密。
- **對話保存**：每輪 checkpoint 後寫 `AiConversationStore`（P0 已有）。
- **入口遷移**：搜尋頁 ✦／書源管理 AI 修復／閱讀器 AI 替換規則改成「開同一個 Agent
  並帶當時技能」；P1 先保留原固定入口避免少功能，P2 確認無遺漏後再移除。
- **模型不可用**：開 Agent 時若沒設金鑰／服務連不上，只讓 Agent 顯示錯誤，
  核心閱讀完全不經過模型（硬邊界 1、2）。

### 3.2 浮動按鈕（`agent_fab.dart` + 根層掛載）

- 直徑 56 圓形玻璃鈕、右下、✦（auto_awesome）、僅圖示、語意標籤「AI Agent」。
- 掛在 `rootNavigatorKey` 之上的 root Overlay，**全 App 一顆**；在 modal／底部面板之下。
- 各畫面避讓（照候選圖）：
  - 書架：分頁欄與搜尋圓鈕之上，留 ≥12。
  - 搜尋頁：右下離底 24；遷移期舊 ✦ 仍在，點了開同一 Agent。
  - 閱讀器：平時不出現；點畫面中央一下與閱讀選單同列出現，3 秒或開始捲動後淡出（D6）。
  - 書源管理：底部工具欄之上；多選／批次模式隱藏。
  - 有鍵盤頁面：鍵盤開時隱藏。
- 不做拖動（D6）。

### 3.3 C－P2 寫入確認卡

- **寫入工具**（`write_tools.dart`）：加入書架、下載、移出書架、改書源、改設定。
  每個工具在 `AiToolRegistry` 標 `AiToolAccess.write`（P0 的分類已備好）。
- **確認卡模型**（`confirmation.dart`）：
  ```
  ConfirmationCard { id, tool, args, preview: String, risk: 'low'|'medium', state }
  流程：模型呼叫 → 不執行 → 產 preview → 推卡入對話 → 讀者按「允許」→ 才 execute
  ```
  一次回覆多筆寫入 → 合成一批卡片，讀者可逐張或「全部允許這批」（D1）。
  讀者拒絕 → 回一句事實（`AgentRejected`）讓模型改，不算讀不懂。
- **批量寫入**：沿用現有背景工作插槽（D7），不新增第五件。
- **隱私**：確認卡 preview 只呈現可見欄位；不進日誌、不進對話保存的純文字欄以外。

### 3.4 D－P3 通用能力

- 技能 = 開場提示 + 工具組（`skills.dart`），**不重寫迴圈**：
  - 摘要／長文問答：只讀工具 `read` 分段 → 模型整理。
  - 翻譯：文字直接交模型，不讀書源。
  - 整理目錄：只讀 `read` + 書籍目錄 → 模型結構化。
  - 朗讀腳本：只讀 `read` → 產 TTS 友善文本（走既有 `TTSService` 的資料格式）。
- 每個技能在 Agent 頁以「開場提示」呈現，讀者點了帶入對話。

---

## 4. E｜動畫路線乙、掉幀、骨架（既有功能的精修）

### 4.1 E1 改目標文件（路線乙第 1 步）

**自評審發現**：這三份 ADR 已體現路線乙原則——ADR 0036 第 1 條（2026-12-08 定
「點下去要輕」）、第 11 行（「要不要修看使用者在手機上感不感覺得到」）、
ADR 0037 五個策略與場景對照表、ADR 0023 的「流暢優先、等待其次（11-16 放寬為
等待變短而流暢不受影響可做）」都已在。故本步**不是重寫**，而是：

- 在 ADR 0023／0036／0037 與 `DESIGN.md` 原則 1 補一句交叉引用與落款，
  明確「電腦量測只抓工作量有沒有變多、不拿門檻判卡不卡」為現行共識，
  不改既有的三條標準、五個策略與代價取捨（避免違反已定案決策）。
- §4.2 的節奏表是給路線乙第 2、3 步的盤點與統一結果，做為草稿交付。

### 4.2 E2+E3 節奏盤點與統一節奏

| 類別 | 現況 | 統一節奏 |
|---|---|---|
| 換頁（PageView） | `AppPageTransition` 7 種可選 | 維持可選，預設不變；只統一時長上界 |
| 骨架呼吸 | 開 App／播放器／進書源管理 | 資料到了骨架當場停住（E6 合併處理） |
| 等資料 | 無統一等待語義 | 一律「先顯示骨架、資料到即停」，不攤動畫 |
| 換場 | `AppTransitionSwitch` | 沿用，工作流不變 |
| 面板 | 底部面板 | 沿用 Material 曲線，不改 |
| 捲動 | 目錄甩動 | 見 E5（改互動壓幀） |

### 4.3 E4 逐類改程式

照 §4.2 逐類套用；每類改完用 `tool/frame_budget_compare.sh` 量前後，
表寫進 commit message（AGENTS.md 要求）。本輪按最克制原則只改有量測差異的類。

### 4.4 E5 掉幀剩余

- 甩動目錄約 24 幀／段：主因每幀新建 2–3 列 + 讀屏資訊更新；改成
  「甩動時只畫可見列、停手再補讀屏資訊」（改互動，不改版型）。
- 書源管理進出多選（ADR 0037 策略五）：照策略五的微調版型，
  沿用既有元件，不引入新配色。

### 4.5 E6 骨架呼吸時建內容

選「資料到了骨架當場停住」：在 `lib/shared/widgets/skeleton/` 的共用骨架層
監聽資料到位訊號，收到就立刻停止呼吸並換上內容（另一路「骨架內部換內容」改動更大，
按 ADR 0030 選最克制）。@video/reader 大目錄不碰。

---

## 5. TDD 與驗證策略

### 5.1 TDD（先紅後綠，逐模組）

| 模組 | 先寫的測試（紅） | 再寫的實作（綠） |
|---|---|---|
| A1 | `title_normalizer_test`（簡繁/全半角/同名不同部）、`text_segmenter_test`（不切句）、`title_extractor_test`（submit_titles 工具呼叫、confidence） | 對應三個dart |
| A2 | `image_find_state_test`（狀態機轉移、取消、並行上限） | `image_find_page.dart` |
| A4 | `shelf_download_skip_test`（標記書不被補排） | DB 欄位 + download 跳過 |
| B | `agent_tools_test`（工具組只讀、導出名字不變）、`agent_page_test`（模型不可用只錯 Agent） | P1 |
| C | `confirmation_test`（未允許不 execute、批量、拒絕回事實） | P2 |
| D | `skills_test`（技能 = 提示+工具組） | P3 |
| E | 既有 frame budget 測試 + 新增骨架停住的時序測試 | E4–E6 |

### 5.2 端到端（主鏈路）

1. 搜書：選圖／貼文字 → 確認書名 → 批次搜尋（全局 24 並發、每本 8 秒硬預算）→ 自動加入完全匹配 →
   書架上這批書**沒有正文**、開 App／下拉刷新不被補排。
2. Agent：問「找類似《詭秘之主》的書」→ 只讀工具 → 推薦；
   說「加入書架」→ 出確認卡 → 按允許才加入。
3. 模型不可用：清掉金鑰 → Agent 顯示錯誤，開書／翻頁／下載照常。

### 5.3 檢查清單（合併前全跑）

- `/c/dev/bin/flutter analyze`
- `dart run tool/file_names.dart`（新檔類名與檔名不符要加白名單——上次的教訓）
- 受影響測試目錄全跑（ai_repair、ai_find、ai_replace_rule、ai_agent、ai_extract、
  image_find、search、download、database、skeleton）
- 動到轉場／骨架／開 App／跳章：`tool/frame_budget_compare.sh` 量前後
- CI 全套（PR 或手動 dispatch）
- Code Review：Codex 兩次被 API key 擋則人工核對（圖片序列化、向後相容、隱私邊界、
  寫入確認不可繞過、DB migration）

---

## 6. 隱私與文件（一起改，不可漏）

- `PRIVACY.md` + App 內隱私說明頁：新增「AI Agent／以圖搜書」章節——
  任意內容（書架、閱讀記錄、書源、設定、圖片、對話）可能送到讀者自設的模型；
  圖片與正文不進日誌、不進備份；對話本機 30 天可手動刪。
- `docs/design/screens.md`：浮動按鈕、Agent 頁、確認卡、搜書三頁。
- `docs/adr/README.md`：新增本輪 ADR（寫入確認、動畫節奏）索引。
- `PLAN.md`：做完的項目刪掉那一行。
- 各 `docs/adr/` 分冊與 `docs/proposals/` 狀態：標為已实施。

---

## 7. 風險與緩解

| 風險 | 緩解 |
|---|---|
| DB migration 25 影響同步／備份 | 只加一個欄位，隨 books 現有通道走；TDD 覆蓋補排跳過 |
| 動到 `agent_loop` 四條 AI 功能 | 只加對話預算接點，不改既有機制；422 項 AI 測試回歸 |
| 浮動按鈕擋內容／與 modal 打架 | 各畫面避讓表 + 根 Overlay 層級；真機手勢按 D6 |
| 寫入工具繞過確認 | 確認卡是唯一執行入口，execute 只接受已授權 cardId；測試覆蓋 |
| Codex 審查不可用 | 人工核對 + CI；如實寫進 PR |

---

## 8. _commit 切分（Conventional Commits，本文繁體）

1. `docs(adr): 拍板 D1–D7 與動畫節奏，補全量技術架構方案`
2. `feat(ai): A 搜書引擎：書名抽取、正規化、文本分段`
3. `feat(search): A 搜書頁面與搜索入口、不自動下載標記`
4. `feat(ai): B AI Agent P1 只讀對話與全 App 浮動按鈕`
5. `feat(ai): C 寫入工具與確認卡`
6. `feat(ai): D P3 通用能力技能`
7. `perf(ui): E 動畫節奏統一、掉幀與骨架呼吸`
8. `docs: 全量文件更新與 Bot 交接`

全部在同一分支，一個 PR 到 `beta`。

---

## 9. 自評審記錄（2026-12-09）

對照代码图谱、現行 ADR 與高風險目錄清單逐項核對，發現並修掉以下問題：

| # | 發現 | 處理 |
|---|---|---|
| 1 | ADR 0023／0036／0037 已體現路線乙原則，原本寫「改成」有違反已定案決策之嫌 | §4.1 改為「補交叉引用與落款、不重寫三條標準／五個策略」 |
| 2 | §2.3 背景工作「第五插槽以外」與 D7「不加第五件」自相矛盾 | 統一為「沿用现有 AI 找書插槽、用 kind 區分；不容許才就地擴充、仍不新增插槽」，並標註需先核對 `background_work/` |
| 3 | DB schema 24→25 屬高風險目錄，且 `.g.dart` 禁手改 | §2.5 標死走 build_runner、onUpgrade 實測舊庫升級 |
| 4 | 待決項是否全部拍板 | 已全部拍板：D1–D7（§0.1）、搜書五項（§0.2）、動畫節奏（§0.3）、視覺邊界（§0.4），無空格 |
| 5 | 「不重複造輪子」核對 | 圖片內容塊／工具註冊表／對話保存／迴圈／背景工作／下載決策／同步備份通道全部复用既有，新寫的只有抽取正規化、確認卡、技能表與 UI |
| 6 | 全新頁面視覺需 owner 在圖上選 | owner 已授權一次性做完、不再逐一確認；照 ADR 0030 選最克制（既有配色＋候選圖定稿），寫明於 §0.4 |

**結論**：方案自評審通過，無阻塞項，進入 TDD 開發。
