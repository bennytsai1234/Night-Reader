package com.inkpage.reader

import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 長按桌面圖示的捷徑「繼續：書名」。指哪本書、名稱寫什麼由 Dart 端的
 * `ContinueShortcut` 決定，這裡只交給系統；點了捷徑的那一次留給 Dart 來取
 * （`ContinueShortcutOpener`），點捷徑開 App 時 Dart 還沒開始聽。
 */
object ContinueShortcut {
    private const val ACTION_OPEN = "com.inkpage.reader.continue_shortcut.OPEN"
    private const val EXTRA_BOOK_URL = "bookUrl"

    /** 一直用同一個：換了書，釘在桌面上的那個也跟著換。 */
    private const val ID = "continue"

    private var channel: MethodChannel? = null

    /** 點了捷徑、Dart 還沒取走的那本書。 */
    private var opened: String? = null

    fun install(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        val channel = MethodChannel(messenger, "night_reader/continue_shortcut")
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show", "hide" -> {
                    val label = call.argument<String>("label")
                    val bookUrl = call.argument<String>("bookUrl")
                    if (label.isNullOrEmpty() || (call.method == "show" && bookUrl == null)) {
                        result.error("bad_args", "label and bookUrl are required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        result.success(update(app, label, bookUrl))
                    } catch (e: Exception) {
                        // 例如手機剛開機還沒解鎖，系統不給用。
                        result.error("shortcut_failed", e.message, null)
                    }
                }
                "takeOpened" -> {
                    result.success(opened)
                    opened = null
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * 點了捷徑的 intent 記下來、通知 Dart。從「最近使用」重開夜讀時系統會把
     * 上次的 intent 再交一次，那次不算。
     */
    fun openIfAsked(intent: Intent?) {
        if (intent?.action != ACTION_OPEN) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        opened = intent.getStringExtra(EXTRA_BOOK_URL) ?: return
        channel?.invokeMethod("opened", null)
    }

    /** [bookUrl] 是 null 時拿掉捷徑。傳回系統收了沒（在背景改太多次會拒絕）。 */
    private fun update(context: Context, label: String, bookUrl: String?): Boolean {
        // Android 7.0 沒有捷徑：當成收了，不用再送。
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) return true
        val manager = context.getSystemService(ShortcutManager::class.java) ?: return true
        if (bookUrl != null) {
            return manager.setDynamicShortcuts(listOf(shortcut(context, label, bookUrl)))
        }
        manager.removeAllDynamicShortcuts()
        // 釘在桌面上的拿不掉，也不停用：點了由夜讀說明。只把書名換掉。
        return manager.updateShortcuts(
            listOf(ShortcutInfo.Builder(context, ID).setShortLabel(label).setLongLabel(label).build()),
        )
    }

    @RequiresApi(Build.VERSION_CODES.N_MR1)
    private fun shortcut(context: Context, label: String, bookUrl: String): ShortcutInfo =
        ShortcutInfo.Builder(context, ID)
            .setShortLabel(label)
            .setLongLabel(label)
            .setIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
            .setIntent(
                // 沿用開著的那個畫面，不重建（重建會丟掉正在看的位置）。
                Intent(context, MainActivity::class.java)
                    .setAction(ACTION_OPEN)
                    .putExtra(EXTRA_BOOK_URL, bookUrl)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            )
            .build()
}
