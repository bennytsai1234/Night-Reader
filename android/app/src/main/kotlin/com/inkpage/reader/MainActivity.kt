package com.inkpage.reader

import android.Manifest
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.icu.text.BreakIterator
import android.net.ConnectivityManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.view.KeyEvent
import android.view.RoundedCorner
import android.view.WindowInsets
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebSettings
import androidx.core.content.FileProvider
import android.content.IntentSender
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.Locale

// 系統的辨識框（local_auth）要 FragmentActivity；audio_service 兩種都有提供。
class MainActivity : AudioServiceFragmentActivity() {
    // 音量鍵翻頁：由閱讀器在狀態變化時設定（reader_volume_keys.dart）；
    // 新的 Activity 從不攔開始。
    private var volumeKeyPaging = false
    private var readerDevice: MethodChannel? = null

    // 本地漫畫的作品資料夾（ComicFolderCopy）：等系統的選資料夾畫面回來。
    private var comicFolder: MethodChannel? = null
    private var comicFolderResult: MethodChannel.Result? = null
    private var comicFolderDest: String? = null

    // 更新前備份：Android 9 以下要先問儲存權限，等系統回覆再繼續存檔。
    private data class PendingBackupSave(
        val source: File,
        val fileName: String,
        val result: MethodChannel.Result,
    )
    private var pendingBackupSave: PendingBackupSave? = null
    private val requestBackupStorage = 31801

    // 接收 PC 傳書：Android 17（API 37）起連區域網路要 ACCESS_LOCAL_NETWORK。
    private var pendingLocalNetworkResult: MethodChannel.Result? = null
    private val requestLocalNetwork = 31802

    override fun onCreate(savedInstanceState: Bundle?) {
        // 系統選字選單（PROCESS_TEXT）交給夜讀：先換成一次文字分享，分享套件
        // 才收得到；帶上夜讀自己的類型，Dart 端一定帶進搜尋，不當成匯入。
        // 重建（例如程序被收掉後還原）不再換一次，免得同一次選字匯入兩次。
        if (savedInstanceState == null) {
            processTextAsShare(intent)?.let(::setIntent)
        }
        super.onCreate(savedInstanceState)
        AppPrivacyWindow.apply(this)
        requestHighestRefreshRate()
        openBackgroundWorkIfAsked(this.intent)
        deleteRetiredNotificationChannels()
    }

    override fun onPause() {
        AppPrivacyWindow.onPause(this)
        super.onPause()
    }

    override fun onResume() {
        AppPrivacyWindow.onResume(this)
        super.onResume()
    }

    override fun onStop() {
        AppPrivacyWindow.onStop(this)
        super.onStop()
    }

    // 夜讀自己打開的畫面（套件選檔案、分享、開網址、系統設定都經過這裡）
    // 回來不算離開（ADR 0083）。startActivity 也會走到這裡。
    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        AppPrivacyWindow.markOwnExcursion()
        super.startActivityForResult(intent, requestCode, options)
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun startIntentSenderForResult(
        intent: IntentSender,
        requestCode: Int,
        fillInIntent: Intent?,
        flagsMask: Int,
        flagsValues: Int,
        extraFlags: Int,
        options: Bundle?,
    ) {
        AppPrivacyWindow.markOwnExcursion()
        super.startIntentSenderForResult(
            intent, requestCode, fillInIntent, flagsMask, flagsValues, extraFlags, options,
        )
    }

    override fun onNewIntent(intent: Intent) {
        // 已經開著時從選字選單進來：同 onCreate 換成文字分享再交給外掛。
        val share = processTextAsShare(intent)
        if (share != null) {
            setIntent(share)
            super.onNewIntent(share)
        } else {
            super.onNewIntent(intent)
        }
        openBackgroundWorkIfAsked(this.intent)
    }

    /**
     * 系統選字選單交給夜讀的 `ACTION_PROCESS_TEXT` 換成文字分享；不是選字
     * intent、或沒有文字時回 null。類型用夜讀自己的，Dart 端看到就知道要
     * 帶進搜尋（[PROCESS_TEXT_MIME]）。
     */
    private fun processTextAsShare(intent: Intent?): Intent? {
        if (intent?.action != Intent.ACTION_PROCESS_TEXT) return null
        val text = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
        if (text.isNullOrEmpty()) return null
        return Intent(Intent.ACTION_SEND).apply {
            type = PROCESS_TEXT_MIME
            putExtra(Intent.EXTRA_TEXT, text)
        }
    }

    // 點了背景工作的通知（BackgroundWorkService）：回到那件工作的頁面。
    // 只認自己的動作，匯入連結與分享照舊交給各自的套件。
    private fun openBackgroundWorkIfAsked(intent: Intent?) {
        if (intent?.action != BackgroundWorkService.ACTION_OPEN) return
        // 同一個 intent 在 Activity 重建時會再交一次，處理過就換掉動作。
        intent.action = Intent.ACTION_MAIN
        BackgroundWork.requestOpen()
    }

    /**
     * 不再用的通知頻道：播放通知換成 `com.night_reader.playback`（`SystemPlayback`），
     * 舊的兩個留著的話，通知設定裡會多出兩個空的類別。
     */
    private fun deleteRetiredNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        for (id in RETIRED_NOTIFICATION_CHANNELS) {
            try {
                manager.deleteNotificationChannel(id)
            } catch (e: SecurityException) {
                // 前景服務還用著它（例如舊版的播放還沒停）：下次開 App 再刪。
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CachedProcessText.install(flutterEngine)
        BackgroundWork.install(this, flutterEngine.dartExecutor.binaryMessenger)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        ProcessExits.install(this, messenger)
        AppPrivacyWindow.install(this, messenger)
        val readerDevice = MethodChannel(messenger, "night_reader/reader_device")
        this.readerDevice = readerDevice
        readerDevice.setMethodCallHandler { call, result ->
            when (call.method) {
                "setVolumeKeyPaging" -> {
                    volumeKeyPaging = call.arguments as? Boolean ?: false
                    result.success(null)
                }
                "topCutoutExtent" -> result.success(topCutoutExtent())
                "setKeepScreenOn" -> {
                    setKeepScreenOn(call.arguments as? Boolean ?: false)
                    result.success(null)
                }
                "setWindowBrightness" -> {
                    setWindowBrightness((call.arguments as? Number)?.toFloat())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // 引擎由 audio_service 留著，Activity 重建時閱讀器還開著、以為已經
        // 說過要攔；新的 Activity 從不攔開始，請它再說一次。
        readerDevice.invokeMethod("volumeKeyReset", null)
        val comicFolder = MethodChannel(messenger, "night_reader/comic_folder")
        this.comicFolder = comicFolder
        comicFolder.setMethodCallHandler { call, result ->
            if (call.method != "pickAndCopy") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val dest = call.argument<String>("dest")
            if (dest == null) {
                result.error("bad_args", "dest is required", null)
                return@setMethodCallHandler
            }
            if (comicFolderResult != null) {
                result.error("busy", "already picking", null)
                return@setMethodCallHandler
            }
            comicFolderResult = result
            comicFolderDest = dest
            @Suppress("DEPRECATION")
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_COMIC_FOLDER)
        }
        MethodChannel(messenger, "night_reader/system_bars").setMethodCallHandler { call, result ->
            when (call.method) {
                "statusBarExtent" -> result.success(statusBarExtent())
                "screenCornerRadius" -> result.success(screenCornerRadius())
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "night_reader/app_installer").setMethodCallHandler { call, result ->
            if (call.method == "isActiveNetworkMetered") {
                result.success(isActiveNetworkMetered())
                return@setMethodCallHandler
            }
            if (call.method != "installApk") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            if (path == null) {
                result.error("bad_args", "path is required", null)
                return@setMethodCallHandler
            }
            try {
                installApk(File(path))
                result.success(null)
            } catch (e: Exception) {
                result.error("install_failed", e.message, null)
            }
        }
        MethodChannel(messenger, "night_reader/backup_export").setMethodCallHandler { call, result ->
            if (call.method != "saveToDownloads") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            val rawName = call.argument<String>("fileName")
            if (path == null || rawName == null) {
                result.error("bad_args", "path and fileName are required", null)
                return@setMethodCallHandler
            }
            val source = File(path)
            if (!isInside(cacheDir, source) && !isInside(filesDir, source)) {
                result.error("invalid_path", "backup must be inside app storage", null)
                return@setMethodCallHandler
            }
            if (!source.isFile) {
                result.error("missing_file", "backup file not found", null)
                return@setMethodCallHandler
            }
            val fileName = rawName
                .replace(Regex("[^A-Za-z0-9._-]"), "_")
                .takeIf { it.isNotEmpty() && it != "." && it != ".." }
                ?: "night-reader-backup.zip"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                saveBackupToMediaStore(source, fileName, result)
            } else if (checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
            ) {
                saveBackupLegacy(source, fileName, result)
            } else {
                pendingBackupSave = PendingBackupSave(source, fileName, result)
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    requestBackupStorage,
                )
            }
        }
        MethodChannel(messenger, "night_reader/local_network").setMethodCallHandler { call, result ->
            when (call.method) {
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "status" -> result.success(localNetworkPermissionStatus())
                "request" -> {
                    if (Build.VERSION.SDK_INT < 37 || localNetworkPermissionGranted()) {
                        result.success("granted")
                        return@setMethodCallHandler
                    }
                    if (pendingLocalNetworkResult != null) {
                        result.error(
                            "busy",
                            "local network permission request already in progress",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    pendingLocalNetworkResult = result
                    requestPermissions(
                        arrayOf(Manifest.permission.ACCESS_LOCAL_NETWORK),
                        requestLocalNetwork,
                    )
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "night_reader/launch_screen").setMethodCallHandler { call, result ->
            if (call.method != "setTheme") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            setLaunchTheme(
                call.argument<String>("light"),
                call.argument<String>("dark"),
                call.argument<String>("mode"),
            )
            result.success(null)
        }
        // 背景瀏覽器通過 Cloudflare 檢查後，夜讀要帶著同樣的 Cookie 與瀏覽器
        // 標識去抓網頁。通行 Cookie 設成網頁程式讀不到（HttpOnly），只能從
        // 系統的 CookieManager 讀。
        MethodChannel(messenger, "night_reader/webview").setMethodCallHandler { call, result ->
            when (call.method) {
                "getCookies" -> {
                    val url = call.arguments as? String
                    if (url == null) {
                        result.error("bad_args", "url is required", null)
                    } else {
                        result.success(CookieManager.getInstance().getCookie(url))
                    }
                }
                // 單獨登出一個書源：CookieManager 沒有刪除單一網站的方法，
                // 也列不出 Cookie 的路徑。對每個網址，把送得到它的每個
                // Cookie 設成立刻過期：網址路徑上的每一層（登入網頁常在
                // /account/login，那裡設的 Cookie 從根目錄看不到）、網站
                // 本身與各層上層網域（帶 Domain 設的才清得掉）都設一次。
                "clearCookies" -> {
                    val urls = (call.arguments as? List<*>)?.filterIsInstance<String>()
                    if (urls.isNullOrEmpty()) {
                        result.error("bad_args", "urls are required", null)
                    } else {
                        val manager = CookieManager.getInstance()
                        for (url in urls) {
                            val uri = android.net.Uri.parse(url)
                            val host = uri.host ?: continue
                            val labels = host.split(".")
                            val domains = (0..maxOf(0, labels.size - 2)).map {
                                labels.drop(it).joinToString(".")
                            }
                            val segments = uri.pathSegments ?: emptyList()
                            val paths = listOf("/") + segments.indices.map {
                                "/" + segments.take(it + 1).joinToString("/")
                            }
                            manager.getCookie(url)
                                ?.split(";")
                                ?.map { it.substringBefore("=").trim() }
                                ?.filter { it.isNotEmpty() }
                                ?.forEach { name ->
                                    for (path in paths) {
                                        manager.setCookie(url, "$name=; Max-Age=0; Path=$path")
                                        for (domain in domains) {
                                            manager.setCookie(
                                                url,
                                                "$name=; Max-Age=0; Path=$path; Domain=.$domain",
                                            )
                                        }
                                    }
                                }
                        }
                        manager.flush()
                        result.success(null)
                    }
                }
                "defaultUserAgent" -> result.success(
                    try {
                        WebSettings.getDefaultUserAgent(applicationContext)
                    } catch (_: Exception) {
                        null
                    },
                )
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "night_reader/battery")
            .setStreamHandler(BatteryStreamHandler(applicationContext))
        MethodChannel(messenger, "com.inkpage.reader/word_segmenter").setMethodCallHandler { call, result ->
            if (call.method != "wordAt") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val text = call.argument<String>("text")
            val offset = call.argument<Int>("offset")
            result.success(
                if (text == null || offset == null) null else wordAt(text, offset),
            )
        }
    }

    // Android 17（API 37）以前沒有 ACCESS_LOCAL_NETWORK，舊系統一律當已允許。
    private fun localNetworkPermissionGranted(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_LOCAL_NETWORK) ==
            PackageManager.PERMISSION_GRANTED

    private fun localNetworkPermissionStatus(): String {
        if (Build.VERSION.SDK_INT < 37) return "granted"
        return if (localNetworkPermissionGranted()) "granted" else "denied"
    }

    // 下次冷啟動時系統啟動畫面用哪個底色；系統會記住，Android 13 起才有。
    // light 是淺色風格，dark 是深色底（black 或深色風格）；mode 是 App 的
    // 深淺設定：light／dark 固定，其他跟隨系統。
    private fun setLaunchTheme(light: String?, dark: String?, mode: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val theme = when (mode) {
            "light" -> launchLightThemes[light]
            "dark" -> launchDarkThemes[dark]
            else -> launchSystemThemes["$light/$dark"]
        } ?: return
        splashScreen.setSplashScreenTheme(theme)
    }

    // App 內更新：開系統安裝程式安裝 APK。Android 一律要使用者在系統畫面
    // 確認；還沒允許本 App「安裝不明應用程式」時，系統會先引導到設定開啟。
    private fun installApk(apk: File) {
        val uri = FileProvider.getUriForFile(this, "$packageName.update_provider", apk)
        startActivity(
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            },
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == requestLocalNetwork) {
            val pending = pendingLocalNetworkResult ?: return
            pendingLocalNetworkResult = null
            val status = when {
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED -> "granted"
                grantResults.isEmpty() -> "cancelled"
                else -> "denied"
            }
            pending.success(status)
            return
        }
        if (requestCode != requestBackupStorage) return
        val pending = pendingBackupSave ?: return
        pendingBackupSave = null
        if (grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        ) {
            saveBackupLegacy(pending.source, pending.fileName, pending.result)
        } else {
            pending.result.error(
                "storage_permission_denied",
                "需要儲存空間權限才能把更新前備份存到下載資料夾",
                null,
            )
        }
    }

    // 更新前備份：Android 10 起用 MediaStore 寫進公開的 Download/NightReader，
    // 不要求權限，卸載 App 也還在；寫入時先標記 pending，大小對了才完成。
    private fun saveBackupToMediaStore(
        source: File,
        fileName: String,
        result: MethodChannel.Result,
    ) {
        Thread {
            val resolver = contentResolver
            val relativePath = "${Environment.DIRECTORY_DOWNLOADS}/NightReader"
            var uri: Uri? = null
            try {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/zip")
                    put(MediaStore.Downloads.RELATIVE_PATH, relativePath)
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val created = resolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    values,
                ) ?: throw IllegalStateException("無法建立下載檔案")
                uri = created
                val expected = source.length()
                var copied = 0L
                resolver.openOutputStream(created)?.use { out ->
                    FileInputStream(source).use { input ->
                        copied = copyStream(input, out)
                    }
                    out.flush()
                } ?: throw IllegalStateException("無法寫入下載檔案")
                if (copied != expected) {
                    throw IllegalStateException("備份檔寫入大小不符")
                }
                val done = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                resolver.update(created, done, null, null)
                val location = "$relativePath/$fileName"
                runOnUiThread { result.success(location) }
            } catch (e: Exception) {
                if (uri != null) runCatching { resolver.delete(uri, null, null) }
                runOnUiThread { result.error("save_failed", e.message, null) }
            }
        }.start()
    }

    // Android 9 以下：公開 Downloads 需要 WRITE_EXTERNAL_STORAGE（已先請求）。
    private fun saveBackupLegacy(
        source: File,
        fileName: String,
        result: MethodChannel.Result,
    ) {
        Thread {
            try {
                val downloads =
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val dir = File(downloads, "NightReader")
                if (!dir.exists() && !dir.mkdirs()) {
                    throw IllegalStateException("無法建立下載資料夾")
                }
                val target = File(dir, fileName)
                if (!isInside(downloads, target)) {
                    throw IllegalStateException("備份檔名不合法")
                }
                val expected = source.length()
                var copied = 0L
                FileOutputStream(target).use { out ->
                    FileInputStream(source).use { input ->
                        copied = copyStream(input, out)
                    }
                    out.flush()
                }
                if (copied != expected) {
                    target.delete()
                    throw IllegalStateException("備份檔寫入大小不符")
                }
                val location = "${Environment.DIRECTORY_DOWNLOADS}/NightReader/$fileName"
                runOnUiThread { result.success(location) }
            } catch (e: Exception) {
                runOnUiThread { result.error("save_failed", e.message, null) }
            }
        }.start()
    }

    private fun copyStream(input: FileInputStream, out: java.io.OutputStream): Long {
        val buffer = ByteArray(64 * 1024)
        var copied = 0L
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            out.write(buffer, 0, read)
            copied += read
        }
        return copied
    }

    // App 內更新：只在不計流量的網路（多半是 Wi-Fi）先在背景下載新版。
    // 沒有網路時系統也回 true；拿不到 ConnectivityManager 時一律當成計流量。
    private fun isActiveNetworkMetered(): Boolean {
        val manager = getSystemService(ConnectivityManager::class.java) ?: return true
        return manager.isActiveNetworkMetered
    }

    // Flutter 引擎的 ICU 不含中文詞典，系統 ICU 有；長按選詞靠這裡斷詞。
    // 標點與空白不算詞，回傳 null 讓 Dart 端只選單一字元。
    private fun wordAt(text: String, offset: Int): List<Int>? {
        if (offset < 0 || offset >= text.length) return null
        val iterator = BreakIterator.getWordInstance(Locale.CHINESE)
        iterator.setText(text)
        val end = iterator.following(offset)
        if (end == BreakIterator.DONE) return null
        // ruleStatus 描述的是剛越過的這個邊界之前的那一段，也就是目標詞。
        val status = iterator.ruleStatus
        val start = iterator.previous()
        if (start == BreakIterator.DONE) return null
        if (status < BreakIterator.WORD_NONE_LIMIT) return null
        return listOf(start, end)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_COMIC_FOLDER) return
        val result = comicFolderResult ?: return
        val dest = comicFolderDest
        comicFolderResult = null
        comicFolderDest = null
        val tree: Uri? = data?.data
        if (resultCode != RESULT_OK || tree == null || dest == null) {
            result.success(null)
            return
        }
        // 複製可能要一陣子，不佔主執行緒；進度與結果交回主執行緒送給 Dart。
        Thread {
            try {
                val destDir = File(dest)
                // 目的地與資料夾名稱都要在該在的地方：解開捷徑、只看路徑的
                // 每一層，不是字串前綴（/cache 與 /cache_other 是兩個地方；
                // minSdk 24 沒有 java.nio.file.Path，自己比對邊界）。
                if (!isInside(cacheDir, destDir)) {
                    runOnUiThread {
                        result.error("invalid_dest", "dest is outside the cache folder", null)
                    }
                    return@Thread
                }
                val target = File(destDir, ComicFolderCopy.nameOf(contentResolver, tree))
                if (!isInside(destDir, target)) {
                    runOnUiThread {
                        result.error("invalid_dest", "folder name escapes dest", null)
                    }
                    return@Thread
                }
                ComicFolderCopy.copy(contentResolver, tree, target) { done, total ->
                    runOnUiThread {
                        comicFolder?.invokeMethod(
                            "progress",
                            mapOf("done" to done, "total" to total),
                        )
                    }
                }
                runOnUiThread { result.success(target.path) }
            } catch (e: Exception) {
                runOnUiThread { result.error("copy_failed", e.message, null) }
            }
        }.start()
    }

    /** [child] 解開捷徑後在 [root]（也解開捷徑）裡；[root] 本身算在裡面。 */
    private fun isInside(root: File, child: File): Boolean {
        val rootPath = root.canonicalPath.trimEnd(File.separatorChar)
        val childPath = child.canonicalPath
        return childPath == rootPath || childPath.startsWith("$rootPath${File.separator}")
    }

    // 音量鍵翻頁在這裡攔：這是 App 最早拿到按鍵的地方，不看畫面上哪個元件
    // 有焦點，也不經過 Flutter 的按鍵轉送。按住不放的重複事件也翻頁；放開
    // 不做事，但一樣攔下，系統才不會調音量。
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val forward = when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN -> true
            KeyEvent.KEYCODE_VOLUME_UP -> false
            else -> return super.dispatchKeyEvent(event)
        }
        // 鎖住時底下的閱讀器不翻頁，音量鍵照常調音量。
        if (!volumeKeyPaging || AppPrivacyWindow.locked) return super.dispatchKeyEvent(event)
        if (event.action == KeyEvent.ACTION_DOWN) {
            readerDevice?.invokeMethod("volumeKey", forward)
        }
        return true
    }

    // 多數 OEM 預設把未宣告偏好的 app 鎖在 60Hz；在不改變解析度的前提下
    // 挑刷新率最高的 display mode，讓高刷裝置真的以 90/120Hz 渲染。
    private fun requestHighestRefreshRate() {
        try {
            val display = window.windowManager.defaultDisplay ?: return
            val currentMode = display.mode
            val best = display.supportedModes
                .filter {
                    it.physicalWidth == currentMode.physicalWidth &&
                        it.physicalHeight == currentMode.physicalHeight
                }
                .maxByOrNull { it.refreshRate } ?: return
            val attributes = window.attributes
            attributes.preferredDisplayModeId = best.modeId
            // A display mode can expose more than one render rate. On the
            // emulator (and on some high-refresh devices), the best mode can
            // already be active while the framework still selects 60Hz for
            // the app window. Keep the mode hint and add the actual rate hint.
            attributes.preferredRefreshRate = best.refreshRate
            window.attributes = attributes
        } catch (_: Exception) {
            // 拿不到 display 或 OEM 拒絕時維持系統預設，不影響啟動。
        }
    }

    // 閱讀器開著時保持螢幕常亮；只作用在這個視窗，離開 App 系統照常熄屏。
    private fun setKeepScreenOn(on: Boolean) {
        if (on) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    // 這個視窗自己的背光亮度（0–1），不改系統設定；null 恢復跟隨系統
    // （包括系統的自動亮度）。
    private fun setWindowBrightness(value: Float?) {
        val attributes = window.attributes
        attributes.screenBrightness = value?.coerceIn(0f, 1f)
            ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        window.attributes = attributes
    }

    // 畫面上緣被鏡頭挖孔或曲面邊緣佔掉的高度（邏輯像素），與狀態列是否
    // 顯示無關。Flutter 只提供與狀態列合併後的內距，隱藏狀態列的閱讀頁
    // 需要這個不會跟著狀態列跳動的值。取不到 insets 時回傳 null。
    private fun topCutoutExtent(): Double? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return 0.0
        val insets = window.decorView.rootWindowInsets ?: return null
        val cutout = insets.displayCutout ?: return 0.0
        var extentPx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rect = cutout.boundingRectTop
            if (rect.isEmpty) 0 else rect.bottom
        } else {
            cutout.safeInsetTop
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            extentPx = maxOf(extentPx, cutout.waterfallInsets.top)
        }
        return extentPx / resources.displayMetrics.density.toDouble()
    }

    // 狀態列原本佔的上緣高度（邏輯像素），不論目前是否顯示。Flutter 在狀態列
    // 隱藏時只回報挖孔高度，App 以這個值排版，狀態列收起或出現時頁面才不會
    // 跳動。取法與 Flutter 顯示狀態列時的上緣內距一致：狀態列與挖孔、曲面
    // 邊緣的安全距離取大者。取不到 insets 時回傳 null。
    private fun statusBarExtent(): Double? {
        val insets = window.decorView.rootWindowInsets ?: return null
        var extentPx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            insets.getInsetsIgnoringVisibility(WindowInsets.Type.statusBars()).top
        } else {
            @Suppress("DEPRECATION")
            insets.stableInsetTop
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            insets.displayCutout?.let { extentPx = maxOf(extentPx, it.safeInsetTop) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            insets.displayCutout?.let { extentPx = maxOf(extentPx, it.waterfallInsets.top) }
        }
        return extentPx / resources.displayMetrics.density.toDouble()
    }

    private companion object {
        const val PICK_COMIC_FOLDER = 0x4E52

        /** 選字選單轉成的文字分享類型（Dart 端的 `processTextMimeType`）。 */
        const val PROCESS_TEXT_MIME = "text/x-night-reader-search"

        /** 舊的播放通知頻道：改名前的 inkpage，與 2026-11-11 換掉的那個。 */
        val RETIRED_NOTIFICATION_CHANNELS = listOf(
            "com.inkpage.reader.tts",
            "com.night_reader.tts",
        )
    }

    // 換頁轉場中新頁帶的螢幕圓角（logical px）；Android 12 起才量得到。
    private fun screenCornerRadius(): Double? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val insets = window.decorView.rootWindowInsets ?: return null
        val corner = insets.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT) ?: return null
        return corner.radius / resources.displayMetrics.density.toDouble()
    }
}

// 啟動畫面主題（res/values-v31/launch_themes.xml）：跟隨系統的以
// 「淺色風格/深色底」為鍵，固定淺色以淺色風格、固定深色以深色底為鍵。
private val launchSystemThemes = mapOf(
    "plain/black" to R.style.LaunchTheme_System_PlainBlack,
    "plain/paper" to R.style.LaunchTheme_System_PlainPaper,
    "plain/tea" to R.style.LaunchTheme_System_PlainTea,
    "plain/kraft" to R.style.LaunchTheme_System_PlainKraft,
    "plain/bamboo" to R.style.LaunchTheme_System_PlainBamboo,
    "paper/black" to R.style.LaunchTheme_System_PaperBlack,
    "paper/paper" to R.style.LaunchTheme_System_PaperPaper,
    "paper/tea" to R.style.LaunchTheme_System_PaperTea,
    "paper/kraft" to R.style.LaunchTheme_System_PaperKraft,
    "paper/bamboo" to R.style.LaunchTheme_System_PaperBamboo,
    "tea/black" to R.style.LaunchTheme_System_TeaBlack,
    "tea/paper" to R.style.LaunchTheme_System_TeaPaper,
    "tea/tea" to R.style.LaunchTheme_System_TeaTea,
    "tea/kraft" to R.style.LaunchTheme_System_TeaKraft,
    "tea/bamboo" to R.style.LaunchTheme_System_TeaBamboo,
    "kraft/black" to R.style.LaunchTheme_System_KraftBlack,
    "kraft/paper" to R.style.LaunchTheme_System_KraftPaper,
    "kraft/tea" to R.style.LaunchTheme_System_KraftTea,
    "kraft/kraft" to R.style.LaunchTheme_System_KraftKraft,
    "kraft/bamboo" to R.style.LaunchTheme_System_KraftBamboo,
    "bamboo/black" to R.style.LaunchTheme_System_BambooBlack,
    "bamboo/paper" to R.style.LaunchTheme_System_BambooPaper,
    "bamboo/tea" to R.style.LaunchTheme_System_BambooTea,
    "bamboo/kraft" to R.style.LaunchTheme_System_BambooKraft,
    "bamboo/bamboo" to R.style.LaunchTheme_System_BambooBamboo,
    "bean/black" to R.style.LaunchTheme_System_BeanBlack,
    "bean/paper" to R.style.LaunchTheme_System_BeanPaper,
    "bean/tea" to R.style.LaunchTheme_System_BeanTea,
    "bean/kraft" to R.style.LaunchTheme_System_BeanKraft,
    "bean/bamboo" to R.style.LaunchTheme_System_BeanBamboo,
)

private val launchLightThemes = mapOf(
    "plain" to R.style.LaunchTheme_Light_Plain,
    "paper" to R.style.LaunchTheme_Light_Paper,
    "tea" to R.style.LaunchTheme_Light_Tea,
    "kraft" to R.style.LaunchTheme_Light_Kraft,
    "bamboo" to R.style.LaunchTheme_Light_Bamboo,
    "bean" to R.style.LaunchTheme_Light_Bean,
)

private val launchDarkThemes = mapOf(
    "black" to R.style.LaunchTheme_Dark_Black,
    "paper" to R.style.LaunchTheme_Dark_Paper,
    "tea" to R.style.LaunchTheme_Dark_Tea,
    "kraft" to R.style.LaunchTheme_Dark_Kraft,
    "bamboo" to R.style.LaunchTheme_Dark_Bamboo,
)

// 電量與充電狀態；只在 Dart 端有訂閱時才註冊系統廣播。
private class BatteryStreamHandler(private val context: Context) : EventChannel.StreamHandler {
    private var receiver: BroadcastReceiver? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val next = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                batteryOf(intent)?.let(events::success)
            }
        }
        receiver = next
        val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val sticky = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(next, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(next, filter)
        }
        sticky?.let(::batteryOf)?.let(events::success)
    }

    override fun onCancel(arguments: Any?) {
        receiver?.let(context::unregisterReceiver)
        receiver = null
    }

    private fun batteryOf(intent: Intent): Map<String, Any>? {
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level < 0 || scale <= 0) return null
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        return mapOf(
            "percent" to level * 100 / scale,
            "charging" to (
                status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
                ),
        )
    }
}
