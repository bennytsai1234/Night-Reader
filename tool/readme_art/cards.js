window.CARDS = {
  "hero": {"type": "hero", "back": "hero-tablet", "front": "launch", "a": "clip:launch:hold",
    "tablet": {"left": 518, "top": 46, "width": 256}, "phone": {"left": 420, "top": 138, "width": 172}},

  "reading": {"type": "row", "t": 0.3, "dim": 0.5, "w": 196, "items": [
    {"s": "open", "a": "clip:open", "h": "流暢", "p": "開書、換頁<br>都不掉幀"},
    {"s": "reader-kraft_light", "a": "wipe:reader-kraft_light,reader-bamboo_light,reader-tea_dark,reader-plain_dark", "h": "六種風格", "p": "白天、晚上各選一個<br>正文可另選、晚上可純黑"},
    {"s": "tts", "a": "clip:tts", "h": "朗讀", "p": "標出正在讀的那句，可以定時停<br>也能從選到的地方開始念"}
  ]},
  "tidy": {"type": "row", "t": 0.5, "dim": 0.5, "w": 168, "gap": 22, "items": [
    {"s": "hide-before", "a": "fade:hide-before,hide-after", "h": "隱藏廣告", "p": "長按選字按「隱藏」<br>套用替換規則的書都不再出現"},
    {"s": "clean-before", "a": "fade:clean-before,clean-after", "h": "正文整理", "p": "替換規則清掉雜訊<br>簡體轉成繁體<br>選字讓 AI 找出替換規則"},
    {"s": "statusbar-hidden", "h": "隱藏狀態列", "p": "整個螢幕都是正文"},
    {"s": "covers-source", "a": "wipe:covers-source,covers-unified", "h": "統一封面", "p": "書架上的書<br>不用書源的封面"}
  ]},
  "kinds": {"type": "row", "t": 0.7, "dim": 0.5, "w": 196, "items": [
    {"s": "comic", "h": "漫畫", "p": "一路往下捲<br>CBZ 也能匯入"},
    {"s": "audiobook", "h": "有聲書", "p": "一集一集聽<br>離開播放器也能從書架暫停、繼續<br>要離線聽可以選範圍下載"},
    {"s": "illustration", "h": "插圖", "p": "打開「顯示插圖」<br>圖夾在字中間"}
  ]},
  "library": {"type": "row", "t": 0.85, "dim": 0.5, "w": 134, "gap": 18, "items": [
    {"s": "search", "a": "clip:search", "h": "多書源搜尋", "p": "繁簡一起找<br>同一本書合成一筆"},
    {"s": "source-change", "h": "換源", "p": "照章名與章號<br>找回讀到的那一章<br>書籤和標註都還在"},
    {"s": "download", "a": "clip:download:hold", "h": "整本下載", "p": "小說、漫畫放上書架<br>就整本下載"},
    {"s": "local-toc", "h": "本地書", "p": "TXT、EPUB<br>匯入自動分章"},
    {"s": "sync-phone", "a": "devices:sync-phone,sync-tablet", "h": "多台同步", "p": "WebDAV，Android<br>也能用 Google 雲端硬碟"}
  ]},
  "records": {"type": "row", "t": 0.93, "dim": 0.5, "w": 170, "items": [
    {"s": "bookmarks", "h": "書籤", "p": "留一句記號<br>換源、同步後換手機也還在"},
    {"s": "highlights", "h": "標註與備忘", "p": "選字畫上底色或底線<br>旁邊寫自己的備忘"},
    {"s": "reading-stats", "h": "閱讀統計", "p": "今天、本週、總計<br>有聲書的收聽也算"},
    {"s": "shelf-groups", "h": "書架分組", "p": "自己建分組<br>一本書可以同時在好幾組"}
  ]},
  "sources": {"type": "row", "t": 1, "dim": 0.55, "w": 170, "moon": [430, -255], "items": [
    {"s": "source-check", "h": "書源校驗", "p": "批次找出失效的書源<br>也能逐步除錯"},
    {"s": "ai-repair", "h": "AI 修復", "p": "用自己的 AI 修好書源<br>校驗通過才換上"},
    {"s": "ai-create-source", "h": "AI 建立書源", "p": "貼一個網址，AI 寫出書源<br>校驗通過才加入"},
    {"s": "ai-find", "h": "AI 找書", "p": "寫一段想看的<br>AI 在書源裡找來推薦"}
  ], "note": ["夜讀不附書源", "網路上搜「Legado 書源」，Android 上在書源網站點「一鍵導入」就會打開夜讀"]},

  "download": {"type": "download"}
}
