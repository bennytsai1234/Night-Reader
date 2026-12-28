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
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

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
            body: '書架、書源、章節、正文快取（含正文裡的插圖）、下載的漫畫圖與有聲書音訊、閱讀進度（有聲書是聽到哪一集第幾秒）、書籤、標註、閱讀設定（含雷點清單）、替換規則、書架分組（名稱、順序與書的分組歸屬）與 TTS 設定會保存在本機資料庫或本機偏好設定中。掃雷只讀手機上已有的小說正文，結果只暫存在本機，不同步、不備份。讀過的小說會留下書名、作者、閱讀時間與開頭幾章算出的一串碼（最多 2 KB）。這串碼不含正文，可以和其他小說的開頭比對，提醒你看過換了書名的同一本書。按「知道了」也會記下書名和作者，避免重複提醒。書移出書架後，這些提醒紀錄還在，只存於本機與完整備份，不同步。「讀過的地圖」會記下小說中看過與朗讀念過的段落位置，以及用來比對段落的代碼。為了跳回原本在讀的地方，這台裝置也會保留跳走前的位置與前後一小段文字。移出書架時這些紀錄仍會保留，清除應用程式資料時會一起刪除。',
          ),
          _NoticeSection(
            title: '字型',
            body: '跟隨手機時，夜讀只在本機讀取系統提供的字型。匯入字型檔時，夜讀會在這台裝置保存一份副本。夜讀的備份與同步只記錄選了哪套字型的識別碼，不包含字型檔、檔名或路徑。',
          ),
          _NoticeSection(
            title: 'Cookie 與 WebView',
            body: '需要登入或驗證的書源可能會保存 Cookie。WebView 書源可能會產生 Cookie、localStorage 與網頁快取，可在「關於夜讀」的「清除網頁資料」清除。',
          ),
          _NoticeSection(
            title: '網路請求',
            body: '搜尋、詳情、目錄、正文與正文裡的插圖、漫畫的圖、有聲書的音訊（播放與下載）、封面與書源驗證會向使用者配置的書源或網址發出請求，請求可能包含 User-Agent、Headers 與 Cookie。選了思源黑體、思源宋體或霞鶩文楷時，會從 GitHub 下載一次字型檔，請求不帶任何個人資料。',
          ),
          _NoticeSection(
            title: '對話助手',
            body: '在「對話助手」按「送出」時，夜讀會把你這次與先前的要求、處理結果摘要，以及助手查詢的設定值送到你選的 AI 服務。書名、作者和分組在手機上比對，書架資料與正文不會自動送出。助手不能查看或更改金鑰、登入資料與同步帳號。請勿在對話中輸入帳密。交給其他 AI 任務時會帶入這次的描述，依該任務的範圍送出。換服務、模型或思考程度後，繼續對話前會先問你。對話存在手機上，可在對話頁清除，不進夜讀的備份或同步，手機的系統備份可能包含。',
          ),
          _NoticeSection(
            title: 'AI 任務偏好',
            body: '找書、修書源、建立書源與找替換規則（含找廣告）的偏好各自存在這台手機，跟著設定進備份，不會跨裝置同步。每次工作只帶上該項偏好。修書源、建立書源與找廣告暫停後繼續時會重讀偏好，找書接續或補充條件時沿用原對話。分享修書源、建立書源、找書或找廣告的完整紀錄時，也會包含送出的偏好。請勿在偏好裡填入帳密或金鑰。',
          ),
          _NoticeSection(
            title: 'AI 修書源',
            body: '在書源管理按「AI 修復」時（「修復異常書源」是每個網站挑一個書源這樣做），會把這個書源的 JSON、使用者寫的修書源偏好、一次書源校驗的結果、試抓的除錯紀錄與抓到了哪些網頁（網址與大小），送到使用者在「AI 服務」填的服務，用使用者的金鑰與模型；AI 要求再試抓、看這個網站的某一頁、讀已經抓到的網頁某一段（可以含網頁的程式）、在裡面找字或試解析，或在書源規則的環境跑一段程式時，送那一次的結果（試抓的每頁最多 6000 字，看的那一頁最多 12000 字，讀的一段最多 20000 字）。登入資料、Cookie 的值與書源變數不送；送出的請求會列出帶了哪些標頭，Cookie 只列名稱。試抓的網頁可能含網站上的個人化內容。沒有設定 AI 服務時，「改用複製給 AI」把書源、修書源偏好、校驗結果、除錯紀錄與試抓到的每個網頁拿掉程式與樣式後的開頭一段（每頁最多 6000 字）複製到剪貼簿，由使用者自己貼給 AI。AI 改書源之前的那一份只存在這台手機，用來還原。',
          ),
          _NoticeSection(
            title: 'AI 建立書源',
            body: '在書源管理按「加入書源 → 從網站建立（AI）」、再按「開始建立」時，會把使用者貼的網址、填的樣本書名、建立書源偏好與那一頁的內容送到「AI 服務」填的服務，用使用者的金鑰與模型；AI 要求看這個網站的某一頁、讀已經抓到的網頁某一段（可以含網頁的程式）、在裡面找字、試解析、試抓，或在書源規則的環境跑一段程式時，送那一次的結果（頁面的長度上限同 AI 修書源）。Cookie 的值不送，送出的請求會列出帶了哪些標頭，Cookie 只列名稱。建立好的書源存在這台手機，和其他書源一樣。',
          ),
          _NoticeSection(
            title: 'AI 找書',
            body: '在搜尋頁按「AI 找書」、再按「開始找書」時，會把使用者寫的描述、找書偏好、選的深度與「不想看的」清單送到「AI 服務」填的服務，用使用者的金鑰與找書的模型；AI 要求搜尋、看書籍詳情、讀章節（一次最多 3000 字）、看發現頁或看書架時，送那一次的結果。書架與閱讀紀錄送的是書名、作者、類別、讀了多久、讀到哪一章與書源給的分類和簡介開頭（含已經移出書架、但讀過的書；自己改寫的簡介不送），書源的登入資料、Cookie 的值與書源變數不送。讀章節抓到的片段不存進書庫、不算閱讀時間。每一段找書對話有一個隨機識別碼，支援的服務從第一次詢問就會收到，用來認出同一段對話；補充條件或中斷後繼續時，會一併送出先前的對話。暫停時，接續用的對話留在手機，找完或結束時刪除暫停檔。AI 要查作品的各地譯名時，只把作品名稱送到中文維基百科（zh.wikipedia.org）。每一次找書的描述、推薦、看過沒推薦的書與 AI 的說明存在這台手機的「過去的找書」，可以刪除。',
          ),
          _NoticeSection(
            title: 'AI 產生替換規則',
            body: '在小說正文選字後，從選單按「AI 找替換規則」，夜讀把書名、書源名稱、你寫的找替換規則偏好與本章文字送到你在「AI 服務」填的服務，用你填的金鑰與模型。送出的章節內容包含選到的字（最多 6,000 字）與前後各最多 3,000 字，本地書的書源名稱填「本地書」。夜讀也會送出這本書已存其他章的檢查章數、相似處數，以及最多 10 個相似片段（各最多 200 字，附章節序號）。試套發現可能誤刪正文、請 AI 修正時，每條規則最多再送 3 個可能誤刪的片段（各最多 200 字，附章節序號與試套警告）。已知的書源登入資料、Cookie 值與書源變數會從送出的文字遮掉，插圖與本地檔案路徑也不送。這些內容由該服務依自己的政策處理。夜讀只儲存你勾選並按「儲存」的替換規則。',
          ),
          _NoticeSection(
            title: 'AI 找廣告',
            body: '在替換規則頁按「AI 找廣告」、再按「開始找」時，夜讀從書架挑最多 12 本小說（或照你選的書），只讀手機裡已經存好的章節，把你寫的要求、找替換規則偏好、這些書的書名與書源名稱、每本最多 2 章的片段（每章最多約 1,800 字，附章節序號），以及每本最多 8 行在好幾章重複出現的字（各最多 80 字）送到你在「AI 服務」填的服務，用你填的金鑰與模型。本地書的書源名稱填「本地書」。試套發現可能誤刪正文、請 AI 修正時，會送出試套結果，每條規則最多再送 3 個可能誤刪的片段（各最多 200 字，附書名、章節序號與試套警告）。暫停後繼續時，會一併送出先前的對話。已知的書源登入資料、Cookie 值與書源變數會從送出的文字遮掉，插圖與本地檔案路徑也不送。暫停時，接續用的對話留在手機，處理完結果或結束時刪除。這些內容由該服務依自己的政策處理。夜讀只儲存你勾選並按「儲存」的替換規則。',
          ),
          _NoticeSection(
            title: '備份資料',
            body: '備份檔會包含書架、書架分組（名稱、順序與書的分組歸屬）、書源、閱讀進度、書籤、標註、看過與念過的段落、設定（含雷點清單、搜尋與發現書單的隱藏與放回紀錄）、規則、閱讀統計（含收聽時間）與已快取正文等資料，以及書源的登入資料（登入表單填的帳號密碼、登入標頭與 Cookie）、AI 服務設定（服務網址、金鑰、模型與找書的模型）、過去的找書與小說改名提醒紀錄（含比對用的碼）。正文裡的插圖、下載的漫畫圖與有聲書音訊、本地書的原檔不在備份裡；還原後，網路書的插圖與漫畫會照書架自動下載重新抓，有聲書的音訊要自己再下載。跳走前的位置與前後文字不會放進夜讀的完整備份。備份檔目前不加密，請自行保存於可信位置。手機本身的系統備份（例如 Google 或 iCloud 備份）如果開著，可能把夜讀存在手機上的資料一併帶走，包含書源的登入資料、AI 服務的金鑰與對話助手的對話，由手機的設定決定。',
          ),
          _NoticeSection(
            title: '同步',
            body: '設定了同步空間（Google 雲端硬碟或 WebDAV）時，書架上的書（書名、作者、書源網址、自訂的封面與簡介）、書架分組（名稱、順序與書的分組歸屬，本地書除外）、閱讀進度（讀到第幾章第幾個字，有聲書是聽到哪一集第幾秒）、書籤（留在哪一句與那一句的字）、標註（畫到的字、在哪一章、顏色與備忘）、書源、替換規則、閱讀、外觀、書架與搜尋的設定（含雷點清單、搜尋的屏蔽詞、搜尋與發現書單的隱藏與放回紀錄）、閱讀統計（每本書讀了多久）、書源的登入資料（登入表單填的內容、登入後的身分資料與網站的 Cookie）、過去的找書與 AI 找書「不想看的」清單，以及 AI 服務設定（服務網址、金鑰、模型與找書的模型）會存到使用者自己的同步空間，不經過其他伺服器。看過與念過的段落、跳走前的位置與前後文字都不同步。按「同步本地書」時，書架上本地書（TXT、EPUB）的原檔與本地漫畫的每一話（CBZ），與它的書名、作者、檔案大小、章名也會存到同步空間。Google 雲端硬碟只用夜讀專屬的隱藏資料夾，讀不到雲端硬碟裡的其他檔案；這台手機只記下登入的 Google 帳號（電子郵件），授權由 Google Play 服務保管。同步空間的種類與帳密只存在這台手機的設定裡，備份不帶、還原也不寫；別人分享的備份還原後不會把同步送到對方的伺服器。同步的資料不加密。',
          ),
          _NoticeSection(
            title: '桌面捷徑',
            body: '在 Android 上，長按夜讀圖示會出現「繼續：書名」，最近看的那本書的書名會交給手機桌面顯示。「離開時」選了蓋住畫面或解鎖時，只寫「繼續閱讀」，不交出書名。夜讀不會把它送到網路上。',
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
  bool _requesting = false;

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
          // 等狀態查完才揭開：查完前不知道各權限的狀態，留白；重查時
          // FutureBuilder 保留上次資料。
          ready: snapshot.hasData || snapshot.hasError,
          children: [
            _buildPermissionSection(snapshot),
            ..._noticeSections(context, const [
              _NoticeSection(
                title: '檔案',
                body: '匯入字型檔、匯入本地書、匯入/匯出書源、建立備份與從備份檔還原會透過系統檔案選擇器或分享面板讀取、建立檔案。App 只處理使用者選取或分享的檔案，不要求 Android 所有檔案存取權。',
              ),
              _NoticeSection(
                title: '網路',
                body: '網路權限用於搜尋書籍、載入章節、下載封面、同步 Cookie、多台手機同步、WebView 驗證與書源除錯。',
              ),
              _NoticeSection(
                title: '通知與背景任務',
                body: '朗讀的播放控制，與修書源、AI 建立書源、校驗書源、AI 找書、AI 找廣告、放到背景的搜尋、自動換源的進度會使用通知權限；拒絕時這些照常進行，只是通知欄看不到。在 Android 上，它們跑的時候會開前景服務，離開夜讀、關螢幕也繼續；iPhone 離開夜讀後由系統決定，被系統收掉的下次打開顯示已暫停。其他背景任務會受到系統省電與背景執行設定限制。',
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
        await _requestPermission(item.target!);
      case null:
        return;
    }
  }

  /// 系統一次只問一個：還在問的時候再按不理。
  Future<void> _requestPermission(AppPermissionTarget target) async {
    if (_requesting) return;
    _requesting = true;
    try {
      await _permissionService.request(target);
    } catch (error, stackTrace) {
      final message = failureMessage('要求權限', error, stackTrace);
      if (mounted) AppNotice.of(context).show(message);
    } finally {
      _requesting = false;
      _refreshPermissionSnapshot();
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
