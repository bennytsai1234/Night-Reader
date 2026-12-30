package com.inkpage.reader

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PerformanceHintManager
import android.os.Process
import android.os.SystemClock
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/**
 * 正文捲動時請系統維持處理器速度（Dart 的 `ScrollBoost`，什麼時候要、要不要
 * 都由它決定）。
 *
 * 用系統的效能提示（Android 12 起）：回報每一幀都做不完，系統就提高主執行緒與
 * 繪製執行緒的處理器速度；放掉時關閉這次提示。照實回報時系統會把耗時往目標推，
 * 提早做完反而降速，所以固定回報目標的一倍半。開提示與回報都在自己的執行緒，
 * 不佔畫面的時間。
 */
object ScrollBoost {
    /** 整個程序一個：引擎或 Activity 重建會再 [install] 一次。 */
    private var booster: Booster? = null

    fun install(context: Context, messenger: BinaryMessenger) {
        if (booster == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            booster = context.applicationContext
                .getSystemService(PerformanceHintManager::class.java)?.let(::Booster)
        }
        val booster = booster
        MethodChannel(messenger, "night_reader/scroll_boost").setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> if (booster == null) result.success(false) else booster.supported(result)
                "hold" -> {
                    booster?.hold()
                    result.success(null)
                }
                "release" -> {
                    booster?.release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private class Booster(private val manager: PerformanceHintManager) : Runnable {
        private val worker by lazy {
            Handler(HandlerThread("scroll-boost").apply { start() }.looper)
        }

        // 以下只在 worker 上動。
        private var session: PerformanceHintManager.Session? = null
        private var until = 0L

        fun supported(result: MethodChannel.Result) {
            worker.post {
                // 不支援的手機傳回負數。
                val supported = manager.preferredUpdateRateNanos > 0
                Handler(Looper.getMainLooper()).post { result.success(supported) }
            }
        }

        fun hold() {
            worker.post {
                until = SystemClock.uptimeMillis() + LEASE_MS
                if (session != null) return@post
                session = try {
                    manager.createHintSession(threads(), FRAME_NANOS)
                } catch (_: RuntimeException) {
                    null
                }
                if (session != null) run()
            }
        }

        fun release() {
            worker.post(::close)
        }

        override fun run() {
            val session = session ?: return
            // Dart 那邊沒有再要求（卡住或已經不在）也會放掉。
            if (SystemClock.uptimeMillis() > until) return close()
            try {
                session.reportActualWorkDuration(FRAME_NANOS * 3 / 2)
            } catch (_: RuntimeException) {
                return close()
            }
            worker.postDelayed(this, FRAME_NANOS / 1_000_000)
        }

        private fun close() {
            worker.removeCallbacks(this)
            session?.close()
            session = null
        }

        /**
         * 畫面用的執行緒：主執行緒與引擎的繪製執行緒（`1.raster`，引擎在同一個
         * 程序裡重建過就是 `2.raster`）。
         */
        private fun threads(): IntArray {
            val raster = File("/proc/self/task").listFiles().orEmpty().filter {
                try {
                    File(it, "comm").readText().trim().endsWith(".raster")
                } catch (_: IOException) {
                    false
                }
            }.mapNotNull { it.name.toIntOrNull() }
            return (listOf(Process.myPid()) + raster).toIntArray()
        }
    }

    /** 每秒 120 格時的一幀。 */
    private const val FRAME_NANOS = 8_333_333L
    private const val LEASE_MS = 1_000L
}
