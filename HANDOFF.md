# 閱讀器離線轟炸第 3 類交接（2026-12-18）

- **目標**　只修畫面邊緣無筆畫時的缺段誤報，保留段落原始差集、真漏畫、一像素錯位與位移不足的判定。
- **進度**　`test/reader-bombard` 已合入 `origin/beta`（`2d4835400`），`80cf81994` 改了 `tool/reader_stress/` 的 `quality.py`、`fling.py`、`bombard.py`、`quality_test.py`、`fling_test.py`，本次交接一併更新 `docs/research/reader-bombard.md` 第 3 類及 `docs/agents/perf-verification.md` 離線壓測段。
- **踩坑**　兩組 `ideal` 仍因第 2 類少走回傳 1，最後一組每字 20 微秒的 `fling` 在理想輪因關機交接主動中止（回傳 2），不可當成已驗收。
- **下一步**　獲准接手後只需重跑每字 20 微秒的 `fling`，核對 347 幀、零失敗，再交主對話驗收及收尾。

## 範圍與判讀

使用者已說「並行修」及「不要用手機 也不要用一些在電腦上因為電腦性能波動會導致效果變差的測試工具實驗框架」。本分支只跑淺色、固定成本的離線重播，不用手機或模擬器，不改 `lib/`、`test/`、`PLAN.md`。第 1、6 類另線處理，第 2、4、5 類保留。

`sampling.dart` 照舊取樣。`quality.py` 的 `missing_blocks` 共用原先 `fling.py` 的部分段落檢查，整段沿用原判定，部分入鏡時只在理想圖有筆畫而當幀空白才判缺段。急捲的 `raw_missing` 獨立列出幀號和原始章段差集，甩動的差集附在對應的 `samples`。全圖仍逐像素比對。

## 已驗證

**Linux 已補完上方「下一步」的重播，可交主對話驗收。** 2026-12-18 在 `77a673ea1` 核對已含 `origin/beta`（`e5758fe2d`），使用 Flutter 3.47.0、Dart 3.13.0、Python 3.14.4、Pillow 12.1.1。下列目錄均在各自電腦的 `.local/reader-stress/`，未進 Git。

- `READER_LIGHT_ONLY=1 FLUTTER_TEST_WALL=10m READER_FIXED_LAYOUT_COST=20 bash tool/reader_stress/run.sh fling` 回傳 0。`20261218-185656-726754/fling.json` 記錄淺色長段落、每字 20 微秒，347 幀、0 失敗，無缺段、像素差異或位移異常。
- `python3 -I -m pytest tool/reader_stress/` 51 項全過，`flutter analyze tool/reader_stress/` 無問題。兩者均回傳 0，紀錄在 `linux-checks/pytest.log`、`linux-checks/analyze.log`。

**Windows 先前結果**　Flutter 3.47.2、Dart 3.13.2、Python 3.12.10、Pillow 12.2.0。

- `quality-checks/` 有兩個先紅後綠的重現案例和快測紀錄。`python -I -m pytest tool/reader_stress/` 51 項全過，漏畫、只漏一列筆畫、一像素錯位均抓到，另驗證整段消失與整段空白。`flutter analyze tool/reader_stress/` 無問題，推送檢查通過，交接前 `tool/beta_state.sh` 回傳 0。
- 每字 2 微秒 `ideal`（`20261218-170834-1806`）467 步，失敗 19 步不變，缺段 1 步降為 0，第 206 步保留章 7 段 12。
- 每字 20 微秒 `ideal`（`20261218-171415-1919`）467 步，失敗 66 步不變，缺段 31 步降為 0，第 349–379 步保留章 0 段 60。兩組 `--reference` 均為 0 幀像素不同，失敗步號與位移量逐項符合舊存檔。
- 每字 2 微秒 `fling`（`20261218-171946-2846`）347 幀、0 失敗，判讀與舊存檔相同。每字 20 微秒（`20261218-172335-3654`）只有第一輪取樣完成，勿沿用中斷目錄。

## 接手指令

在本分支根目錄用 PowerShell 執行，沿用既有測試排隊。新工作區先跑 `flutter pub get --offline`。

```powershell
$env:READER_LIGHT_ONLY = '1'
$env:FLUTTER_TEST_WALL = '10m'
$env:READER_FIXED_LAYOUT_COST = '20'
& 'C:\Program Files\Git\bin\bash.exe' tool/reader_stress/run.sh fling
```

檢查新輸出目錄的 `fling.json` 與結束碼 0。主對話負責移除本交接檔、處理 `PLAN.md` 登記、重跑 `& 'C:\Program Files\Git\bin\bash.exe' tool/beta_state.sh`、開 PR 與合併。帶有本交接檔時主線檢查會擋下，尚未合併。
