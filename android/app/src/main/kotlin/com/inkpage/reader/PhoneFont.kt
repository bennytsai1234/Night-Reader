package com.inkpage.reader

import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.fonts.Font
import android.graphics.text.TextRunShaper
import android.os.Build
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.util.Locale

/** 從系統實際排出的文字取字型。手機主題換過字型時，名稱仍可能是 sans-serif。 */
object PhoneFont {
    fun install(messenger: BinaryMessenger) {
        val channel = MethodChannel(
            messenger, "night_reader/phone_font", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        )
        channel.setMethodCallHandler { call, result ->
            if (call.method != "current") {
                result.notImplemented()
            } else {
                try {
                    result.success(current(call.arguments as? String, Typeface.DEFAULT))
                } catch (_: Exception) {
                    // 廠商沒有開放這套字型時，交給平台原本的排字方式。
                    result.success(null)
                }
            }
        }
    }

    fun current(known: String?, face: Typeface): Map<String, Any>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val paint = Paint().apply {
            typeface = face
            textLocale = Locale.TAIWAN
        }
        // 有的手機只替換英文字。中文沿用平台預設時，再問英文。
        for (sample in listOf("一", "A")) {
            val run = TextRunShaper.shapeTextRun(sample, 0, 1, 0, 1, 0f, 0f, false, paint)
            if (run.glyphCount() == 0 || run.getGlyphId(0) == 0) continue
            val font = run.getFont(0)
            // 平台已經用得到的預設檔案，不必再載一整份中日韓字型集合。
            if (isPlatformDefault(font.file?.path)) continue
            return describe(font, known)
        }
        return null
    }

    private fun isPlatformDefault(path: String?) = when (path) {
        "/system/fonts/NotoSansCJK-Regular.ttc",
        "/system/fonts/Roboto-Regular.ttf",
        "/system/fonts/RobotoStatic-Regular.ttf" -> true
        else -> false
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun describe(font: Font, known: String?): Map<String, Any>? {
        val key = "${font.sourceIdentifier}:${font.ttcIndex}"
        if (key == known) return mapOf("key" to key)
        val file = font.file
        val source = if (file != null && file.canRead()) {
            "path" to file.path
        } else {
            val buffer = font.buffer.duplicate().apply { rewind() }
            if (buffer.remaining() !in 1..(64 * 1024 * 1024)) return null
            "bytes" to ByteArray(buffer.remaining()).also { buffer.get(it) }
        }
        return mapOf("key" to key, "index" to font.ttcIndex, source)
    }
}
