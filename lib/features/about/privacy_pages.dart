import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 隱私說明：App 在本機與網路上處理哪些資料。從「關於夜讀」進來。
class PrivacyNoticePage extends StatelessWidget {
  const PrivacyNoticePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '隱私說明'),
      body: GroupedListView(
        children: _noticeSections(context, const [
          _NoticeSection(
            title: '本地資料',
            body: '書架、書源、章節、正文快取（含正文裡的插圖）、下載的漫畫圖與有聲書音訊、本地書原檔、下載的字型、AI Agent 對話、閱讀進度（有聲書是聽到哪一集第幾秒）、書籤、標註、閱讀設定、替換規則、書架分組（名稱、順序與書的分組歸屬）、TTS 設定、閱讀狀態、推薦回饋與推薦快取、書架分類/標籤、連載狀態與結構化字數會保存在本機資料庫、本機檔案或本機偏好設定中。異常章節（亂碼、防盜、疑似串書）的品質紀錄、顯示來源與原始正文版本存在手機上；被標記異常章節的原始 HTML 頁面會暫存，最多 7 天後自動清除。',
          ),
          _NoticeSection(
            title: 'Cookie 與 WebView',
            body: '需要登入或驗證的書源可能會保存 Cookie。WebView 書源可能會產生 Cookie、localStorage 與網頁快取，可在「關於夜讀」的「清除網頁資料」清除。',
          ),
          _NoticeSection(
            title: '網路請求',
            body: '搜尋、詳情、目錄、正文與正文裡的插圖、漫畫的圖、有聲書的音訊（播放與下載）、封面與書源驗證會向使用者配置的書源或網址發出請求，請求可能包含 User-Agent、Headers 與 Cookie。選了思源宋體或霞鶩文楷當字型時，會從 GitHub 下載一次字型檔，請求不帶任何個人資料。接收 PC 本地書庫傳書時會連到同一個 WiFi 的電腦；Android 17 起第一次接收會要求「附近裝置」區域網路權限，只用來做這次傳書。',
          ),
          _NoticeSection(
            title: 'AI 修書源',
            body: '在書源管理按「AI 修復」時（「修復異常書源」是每個網站挑一個書源這樣做），會把這個書源的 JSON、一次書源校驗的結果、試抓的除錯紀錄與抓到了哪些網頁（網址與大小），送到使用者在「AI 服務」填的服務，用使用者的金鑰與模型；AI 要求再試抓、看這個網站的某一頁、讀已經抓到的網頁某一段（可以含網頁的程式）、在裡面找字或試解析，或在書源規則的環境跑一段程式時，送那一次的結果（試抓的每頁最多 6000 字，看的那一頁最多 12000 字，讀的一段最多 20000 字）。登入資料、Cookie 的值與書源變數不送；送出的請求會列出帶了哪些標頭，Cookie 只列名稱。試抓的網頁可能含網站上的個人化內容。沒有設定 AI 服務時，「複製給 AI」把書源、校驗結果、除錯紀錄與試抓到的每個網頁開頭（每頁最多 6000 字）複製到剪貼簿。AI 改書源之前的那一份只存在這台手機，用來還原。',
          ),
          _NoticeSection(
            title: 'AI 修正文規則',
            body: '在閱讀器或書本詳情的「正文修復 → 書源規則修復（AI）」裡，夜讀把書名、作者、書源名稱、目前正文規則、問題樣本章節的正文（最多 2500 字）、原始 HTML 頁面（最多 8000 字）與品質檢查原因送到你在「AI 服務」填的服務，用你填的金鑰與模型。AI 只能提出書源規則（content、nextContentUrl、webJs、sourceRegex、replaceRegex）、字型對映與這本書專屬的替換規則，不接受 AI 改寫或潤飾小說正文；提案會先在樣本原始 HTML 上重播驗證，通過後才由你按儲存。儲存規則不會改動已存章節，重新抓取後才套用；字型對映與這本書專屬規則只套用在這本書。已知的書源登入資料、Cookie 值與書源變數會從送出的文字遮掉。這些內容由該服務依它自己的政策處理，夜讀不經手。',
          ),
          _NoticeSection(
            title: '書架 AI 分類',
            body: '在「AI 服務」開啟「書架 AI 分類」後，書架背景補全會把缺少分類或低信心的書（一次最多 10 本）送到你在「AI 服務」填的服務，用你填的金鑰與模型：送書名、作者、簡介開頭（最多 280 字）、書源給的分類、本地書檔名與共用分類表的 id、名稱、別名和標籤；連載狀態推不出來時，也會把仍未知狀態的書名、作者、書源分類與最新章節標題送去推斷已完結、連載中或休刊。不送章節正文、本地檔案路徑、Cookie、書源金鑰與登入資料；你手動改過並鎖定的分類與狀態不會被覆蓋。這個開關預設關閉，可隨時關閉。分類結果、推斷狀態與分類表版本存在本機資料庫，參與同步與備份。',
          ),
          _NoticeSection(
            title: 'AI 建立書源',
            body: '在書源管理按「加入書源 → 從網站建立（AI）」、再按「開始建立」時，會把使用者貼的網址、填的樣本書名與那一頁的內容送到「AI 服務」填的服務，用使用者的金鑰與模型；AI 要求看這個網站的某一頁、讀已經抓到的網頁某一段（可以含網頁的程式）、在裡面找字、試解析、試抓，或在書源規則的環境跑一段程式時，送那一次的結果（頁面的長度上限同 AI 修書源）。Cookie 的值不送，送出的請求會列出帶了哪些標頭，Cookie 只列名稱。建立好的書源存在這台手機，和其他書源一樣。',
          ),
          _NoticeSection(
            title: 'AI 找書',
            body: '在搜尋頁按「AI 找書」、再按「開始找書」時，會把使用者寫的描述、選的深度與「不想看的」清單送到「AI 服務」填的服務，用使用者的金鑰與找書的模型；AI 要求搜尋、看書籍詳情、讀章節（一次最多 3000 字）、看發現頁或看書架時，送那一次的結果。書架與閱讀紀錄送的是書名、作者、類別、讀了多久、讀到哪一章與書源給的分類和簡介開頭（含已經移出書架、但讀過的書；自己改寫的簡介不送），書源的登入資料、Cookie 的值與書源變數不送。讀章節抓到的正文不存、不算閱讀時間。AI 要查作品的各地譯名時，只把作品名稱送到中文維基百科（zh.wikipedia.org）。每一次找書的描述、推薦、看過沒推薦的書與 AI 的說明存在這台手機的「過去的找書」，可以刪除。',
          ),
          _NoticeSection(
            title: '閱讀記憶與推薦',
            body: '「推薦」分頁在本機從書架與閱讀紀錄（書名、作者、分類、自訂標籤、簡介與標註）、你手動標記的閱讀狀態（在讀、已看完、棄讀）與推薦回饋（喜歡、不感興趣、已加入書架）整理閱讀偏好，再向你加入的書源搜尋符合的書。閱讀狀態與推薦回饋會進手動備份，設定同步空間時也會同步；冷啟動選的題材與作者偏好會備份、同步。預先算好的偏好、推薦快取與推薦結果只存在這台手機，還原或同步後重新計算；AI 重排的同意與開關只留在各台，不進備份也不同步。沒開啟 AI 重排時完全在本機與書源搜尋完成。只有在「AI 服務」開啟「推薦 AI 重排」並按「同意並開啟」後，重新整理推薦時才會把精簡偏好（作者、題材、關鍵詞與權重、讀完幾本）與最多 20 本候選書的書名、作者、題材、短簡介與書源數送到你設定的 AI 服務，用你填的金鑰與模型；不會送完整閱讀歷史、書架清單、章節正文、Cookie、書源金鑰或登入資料。AI 只能重排清單裡的候選並給短理由，不能新增書；它回的 id 不在清單裡會被丟掉。AI 重排預設關閉，可隨時關掉。',
          ),
          _NoticeSection(
            title: 'AI 搜書（圖片或文字）',
            body: '在搜尋頁按圖片鈕選一張圖或貼上一段文字，再按「辨識書名」時，夜讀把圖片或那段文字送到你在「AI 服務」填的服務，用你填的金鑰與找書模型。文字一次最多 5 萬字；超過約 2 萬字會依段落切開、各段分別送出，不會切斷句子。選的圖片會在挑選時壓縮以減少上傳量。書名確認頁會再提醒你「這段文字會送到你設定的 AI 服務」，並可增刪抽出的書名。書源的登入資料、Cookie 的值與書源變數不送。抽出的書名與自動加入的書存在這台手機；圖片、貼上的原文與模型回傳的原始辨識文字不保存、不同步，也不寫進崩潰日誌或 AI 修復紀錄。這些內容由那個服務依它自己的政策處理，夜讀不經手。',
          ),
          _NoticeSection(
            title: 'AI 產生替換規則',
            body: '在小說正文選字後按「⋮ → AI 找替換規則」，夜讀把書名、書源名稱與本章文字送到你在「AI 服務」填的服務，用你填的金鑰與模型。送出的章節內容包含選到的字（最多 6,000 字）與前後各最多 3,000 字，本地書的書源名稱填「本地書」。夜讀也會送出這本書已存其他章的檢查章數、相似處數，以及最多 10 個相似片段（各最多 200 字，附章節序號）。試套發現可能誤刪正文、請 AI 修正時，每條規則最多再送 3 個可能誤刪的片段（各最多 200 字，附章節序號與試套警告）。已知的書源登入資料、Cookie 值與書源變數會從送出的文字遮掉，插圖與本地檔案路徑也不送。這些內容由該服務依自己的政策處理。夜讀只儲存你勾選並按「儲存」的替換規則。',
          ),
          _NoticeSection(
            title: 'AI Agent',
            body: '用全 App 的浮動 ✦ 按鈕打開 Agent 時，你說的話、目前所在的頁面與正在看的書（書名、作者、章節）會送到你在「AI 服務」填的服務，用你填的金鑰與找書模型；Agent 選用的工具會照工具用途再讀書架、書籍詳情、章節正文、發現頁或設定。加入書架、下載、改書源、改設定等會改資料的工具，一律先給你看一張確認卡、你按允許才做。書源的登入資料、Cookie 的值與書源變數不送；你給的內容（含書架、閱讀紀錄、書源、設定、圖片與對話）由那個服務依它自己的政策處理，夜讀不經手。開書、翻頁、跳章、朗讀與下載等核心閱讀不經過模型，沒設金鑰或服務不可用時照常能讀。對話只存在這台手機的獨立目錄，保留 30 天、可手動刪除，不同步；手動備份、App 更新前的自動備份與 Android 系統備份會包含對話，圖片與正文不進日誌。夜讀沒有自己的 Agent 伺服器，也不收集你的對話。',
          ),
          _NoticeSection(
            title: '備份資料',
            body: '備份檔會包含書架、書架分組（名稱、順序與書的分組歸屬）、書源、閱讀進度、書籤、標註、設定、規則、閱讀統計（含收聽時間）、閱讀狀態、推薦回饋、已快取正文與正文品質紀錄等資料，以及本地書原檔（InkpageBooks）、下載的字型、AI Agent 對話、書源的登入資料（登入表單填的帳號密碼、登入標頭與 Cookie）、AI 服務設定（服務網址、金鑰、模型與找書的模型）與過去的找書。備份預設會帶書源的登入資料與 AI 金鑰，可在建立備份時關掉「包含登入資料與 AI 金鑰」；備份檔不加密，含金鑰與 Cookie 時請自行保存於可信位置，不要分享。正文裡的插圖、下載的漫畫圖與有聲書音訊不在備份裡；還原後，網路書的插圖與漫畫會照書架自動下載重新抓，有聲書的音訊要自己再下載。Android 更新 App 前會自動建立一份完整備份，存到手機的「下載/NightReader」資料夾（Android 10 以下可能先問儲存權限）；備份無法建立或儲存時不會繼續更新。Android 系統的 App 自動備份會包含資料庫、設定、書源登入資料、本地書、字型與 AI 對話，不含快取、排版快取與更新下載。',
          ),
          _NoticeSection(
            title: '同步',
            body: '設定了同步空間（Google 雲端硬碟或 WebDAV）時，書架上的書（書名、作者、書源網址、自訂的封面與簡介）、書架分組（名稱、順序與書的分組歸屬，本地書除外）、閱讀進度（讀到第幾章第幾個字，有聲書是聽到哪一集第幾秒）、書籤（留在哪一句與那一句的字）、標註（畫到的字、在哪一章、顏色與備忘）、書源、替換規則、閱讀、外觀、書架與搜尋的設定（含搜尋的屏蔽詞）、閱讀狀態、推薦回饋與冷啟動的題材／作者偏好、閱讀統計（每本書讀了多久）、書源的登入資料（登入表單填的內容、登入後的身分資料與網站的 Cookie）、過去的找書與 AI 找書「不想看的」清單，以及 AI 服務設定（服務網址、金鑰、模型與找書的模型）會存到使用者自己的同步空間，不經過其他伺服器。按「同步本地書」時，書架上本地書（TXT、EPUB）的原檔與本地漫畫的每一話（CBZ），與它的書名、作者、檔案大小、章名也會存到同步空間。Google 雲端硬碟只用夜讀專屬的隱藏資料夾，讀不到雲端硬碟裡的其他檔案；這台手機只記下登入的 Google 帳號（電子郵件），授權由 Google Play 服務保管。同步空間的種類與帳密只存在這台手機的設定裡，備份不帶、還原也不寫；別人分享的備份還原後不會把同步送到對方的伺服器。同步的資料不加密。',
          ),
          _NoticeSection(
            title: '解鎖',
            body: '「離開時」選了「蓋住並解鎖才能打開」或「蓋住，離開 5 分鐘後要解鎖」時，用手機本身的指紋、臉部辨識（iPhone 是 Face ID）或鎖屏密碼解鎖；辨識由手機系統做，夜讀只知道過了沒有，不存、也不送出任何辨識資料。「離開時」這個設定只存在這台手機，不同步、不進備份。',
          ),
          _NoticeSection(
            title: '崩潰日誌與 App 日誌',
            body: '崩潰日誌只記夜讀出事的時候：沒接住的錯誤與啟動失敗（錯誤訊息與程式位置，可能包含網址或書源解析資訊），以及夜讀被系統結束時（例如程式崩潰、沒有回應、使用中記憶體不足），下次開啟照系統記下的原因補寫的一份；每份附上出事前最近的動作與錯誤（例如開始、暫停或結束了哪件工作、正在用哪個書源）。App 日誌是這次與上次開啟夜讀時最近的動作、錯誤與一般日誌（例如書源印出的訊息、通知欄或耳機按了哪個播放鍵）。兩者裡網址的帳號密碼、token 與 Cookie 的值都會先遮掉；只存在手機上，夜讀不會自動上傳，要使用者自己複製或分享出去才會送出。',
          ),
        ]),
      ),
    );
  }
}

/// 權限：上面是目前的權限狀態（可以直接要求或開系統設定），下面是每一種
/// 權限拿來做什麼。從「關於夜讀」進來。
class PermissionsPage extends StatefulWidget {
  const PermissionsPage({super.key, this.service});

  /// 允許測試用可控制的權限查詢，正式頁面使用系統實作。
  final AppPermissionService? service;

  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage>
    with WidgetsBindingObserver {
  late final AppPermissionService _permissionService =
      widget.service ?? AppPermissionService();
  late Future<AppPermissionSnapshot> _permissionSnapshot;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _permissionSnapshot = _permissionService.loadSnapshot();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 從系統設定改完權限回來時重新讀取狀態。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshPermissionSnapshot();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '權限'),
      body: FutureBuilder<AppPermissionSnapshot>(
        future: _permissionSnapshot,
        builder: (context, snapshot) => GroupedListView(
          // 等狀態查完才揭開：骨架先有固定的權限列，換場前改用查到的
          // 真正狀態排字與箭頭；重查時 FutureBuilder 保留上次資料。
          ready: snapshot.hasData || snapshot.hasError,
          children: [
            _buildPermissionSection(snapshot),
            ..._noticeSections(context, const [
              _NoticeSection(
                title: '檔案',
                body: '匯入本地書、匯入/匯出書源、建立備份與從備份檔還原會透過系統檔案選擇器或分享面板讀取、建立檔案。App 只處理使用者選取或分享的檔案，不要求 Android 所有檔案存取權。',
              ),
              _NoticeSection(
                title: '網路',
                body: '網路權限用於搜尋書籍、載入章節、下載封面、同步 Cookie、多台手機同步、WebView 驗證與書源除錯。',
              ),
              _NoticeSection(
                title: '通知與背景任務',
                body: '朗讀的播放控制，與修書源、AI 建立書源、校驗書源、AI 找書、放到背景的搜尋、自動換源的進度會使用通知權限；拒絕時這些照常進行，只是通知欄看不到。在 Android 上，它們跑的時候會開前景服務，離開夜讀、關螢幕也繼續；iPhone 離開夜讀後由系統決定，被系統收掉的下次打開顯示已暫停。其他背景任務會受到系統省電與背景執行設定限制。',
              ),
              _NoticeSection(
                title: '相簿',
                body: '更換書籍封面時可能會開啟系統圖片選取器。iOS 會顯示相簿權限提示，Android 以系統圖片選取流程為主，不要求整個相簿或儲存空間存取權。',
              ),
              _NoticeSection(
                title: '指紋與 Face ID',
                body: '「離開時」選了會解鎖的選項時，夜讀叫出手機系統的指紋、臉部辨識或鎖屏密碼畫面。Android 不用另外允許；iPhone 第一次解鎖時系統會問能不能用 Face ID，不允許時改用手機密碼解鎖。',
              ),
              _NoticeSection(
                title: 'WebView',
                body: '部分書源會使用 WebView 載入網頁、執行必要腳本或完成驗證。WebView 可能產生 Cookie、localStorage 與 cache。',
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionSection(
    AsyncSnapshot<AppPermissionSnapshot> snapshot,
  ) {
    if (snapshot.hasError) {
      return GroupedSection(
        header: '權限狀態',
        children: [
          GroupedRow(
            title: '權限狀態載入失敗',
            subtitle: userErrorReason(snapshot.error!),
            maxSubtitleLines: 4,
            value: '重試',
            showChevron: false,
            onTap: _refreshPermissionSnapshot,
          ),
        ],
      );
    }

    final items =
        snapshot.data?.items ?? _permissionService.loadingSnapshot().items;
    return GroupedSection(
      header: '權限狀態',
      children: [
        for (final item in items) _permissionRow(item),
        GroupedRow(
          leading: _actionIcon(Icons.settings_outlined),
          title: '開啟系統設定',
          accent: true,
          showChevron: false,
          onTap: _permissionService.openSystemSettings,
        ),
        GroupedRow(
          leading: _actionIcon(Icons.refresh_rounded),
          title: '重新整理',
          accent: true,
          showChevron: false,
          onTap: _refreshPermissionSnapshot,
        ),
      ],
    );
  }

  /// 卡片裡的動作列：和權限列同大小的強調色線條圖示。
  Widget _actionIcon(IconData icon) => SizedBox(
    width: AppGrouped.iconTile,
    child: Icon(icon, color: context.colorScheme.primary, size: 24),
  );

  Widget _permissionRow(AppPermissionItem item) {
    final color = _permissionColor(item.tone);
    return GroupedRow(
      // 與圖示方塊同寬，分隔線才會對齊文字起點。
      leading: SizedBox(
        width: AppGrouped.iconTile,
        child: Icon(_permissionIcon(item.tone), color: color, size: 24),
      ),
      title: item.title,
      showChevron: item.action != null,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 112),
        child: UiText(
          item.status,
          textAlign: TextAlign.end,
          style: AppTextStyles.uiSm.copyWith(
            height: 1.3,
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      onTap: item.action == null ? null : () => _handlePermissionTap(item),
    );
  }

  Future<void> _handlePermissionTap(AppPermissionItem item) async {
    switch (item.action) {
      case AppPermissionAction.openSettings:
        // 回到 App 時由 didChangeAppLifecycleState 重新讀取。
        await _permissionService.openSystemSettings();
      case AppPermissionAction.request:
        await _permissionService.request(item.target!);
        _refreshPermissionSnapshot();
      case null:
        return;
    }
  }

  void _refreshPermissionSnapshot() {
    if (!mounted) return;
    setState(() {
      _permissionSnapshot = _permissionService.loadSnapshot();
    });
  }

  IconData _permissionIcon(AppPermissionStatusTone tone) {
    switch (tone) {
      case AppPermissionStatusTone.ok:
        return Icons.check_circle_outline;
      case AppPermissionStatusTone.attention:
        return Icons.info_outline;
      case AppPermissionStatusTone.blocked:
        return Icons.block;
      case AppPermissionStatusTone.neutral:
        return Icons.radio_button_unchecked;
    }
  }

  Color _permissionColor(AppPermissionStatusTone tone) {
    final scheme = Theme.of(context).colorScheme;
    switch (tone) {
      case AppPermissionStatusTone.ok:
        return context.success;
      case AppPermissionStatusTone.attention:
        return scheme.primary;
      case AppPermissionStatusTone.blocked:
        return scheme.error;
      case AppPermissionStatusTone.neutral:
        return AppChrome.of(context).sectionText;
    }
  }
}

List<Widget> _noticeSections(
  BuildContext context,
  List<_NoticeSection> sections,
) {
  final onSurface = Theme.of(context).colorScheme.onSurface;
  return [
    for (final section in sections)
      GroupedSection(
        header: section.title,
        children: [
          GroupedContent(
            padding: const EdgeInsets.symmetric(
              horizontal: AppGrouped.rowPadding,
              vertical: AppSpacing.lg,
            ),
            child: UiText(
              section.body,
              style: AppTextStyles.bodyBase.copyWith(
                height: 1.55,
                color: onSurface,
              ),
            ),
          ),
        ],
      ),
  ];
}

class _NoticeSection {
  const _NoticeSection({required this.title, required this.body});

  final String title;
  final String body;
}
