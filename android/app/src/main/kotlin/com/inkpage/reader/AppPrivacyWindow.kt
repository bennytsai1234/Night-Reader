package com.inkpage.reader

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** 視窗負責即時蓋住。鎖不鎖、什麼時候鎖由 Dart 的 AppLock 決定（ADR 0083）。 */
internal class AppPrivacyWindow(private val activity: Activity) {
    companion object {
        private const val OWN_EXCURSION_WINDOW_MS = 3000L

        // audio_service 留著引擎，重建視窗時沿用目前設定。收到初次設定前先保護。
        private var protect = true
        private var lockActive = false
        private var colors: WindowColors? = null
        private var nextCoverId = 0L
    }

    val locked get() = lockActive

    private var ownExcursionAt = 0L
    private var leaveReason: String? = null
    private var foreground = false
    private var pageColor = Color.BLACK
    private var cover: FrameLayout? = null
    private var coverId = 0L
    private var previousAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
    private lateinit var channel: MethodChannel

    fun install(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "night_reader/app_lock")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "configure" -> {
                    protect = call.argument<Boolean>("cover") ?: false
                    lockActive = call.argument<Boolean>("locked") ?: false
                    applyProtection()
                    result.success(null)
                }
                "markOwnExcursion" -> {
                    markOwnExcursion()
                    result.success(null)
                }
                "clearOwnExcursion" -> {
                    ownExcursionAt = 0L
                    result.success(null)
                }
                "leaveReason" -> result.success(leaveReason)
                "coverId" -> result.success(if (cover == null) null else coverId)
                "uncover" -> {
                    val id = (call.arguments as? Number)?.toLong()
                    if (foreground && id == coverId) removeCover()
                    result.success(null)
                }
                // 系統辨識框在 Android 8 以下要 AppCompat 的佈景，夜讀沒有用。
                "supported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                else -> result.notImplemented()
            }
        }
    }

    fun attach() {
        applyColors()
        applyProtection()
    }

    fun applyColors(value: WindowColors? = colors) {
        val current = value ?: WindowColors.load(activity)
        colors = current
        pageColor = current.applyTo(activity)
        cover?.setBackgroundColor(pageColor)
    }

    private fun applyProtection() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.setRecentsScreenshotEnabled(!protect)
        }
        if (!protect && !locked) removeCover()
    }

    private fun showCover() {
        coverId = ++nextCoverId
        cover?.let {
            it.removeAllViews()
            return
        }
        val decor = activity.window.decorView as ViewGroup
        activity.findViewById<View>(android.R.id.content)?.let { content ->
            previousAccessibility = content.importantForAccessibility
            content.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        val view = FrameLayout(activity).apply {
            setBackgroundColor(pageColor)
            isClickable = true
            isFocusableInTouchMode = true
        }
        decor.addView(view, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        cover = view
    }

    private fun removeCover() {
        val view = cover ?: return
        (view.parent as? ViewGroup)?.removeView(view)
        activity.findViewById<View>(android.R.id.content)?.importantForAccessibility =
            previousAccessibility
        cover = null
        if (foreground) allowScreenshots()
    }

    /** 重試仍由 Dart 核對鎖頁，逾時和點擊都不能自行揭開。 */
    private fun offerRetry(view: FrameLayout) {
        val id = coverId
        view.postDelayed({
            if (!foreground || cover !== view || id != coverId || view.childCount != 0) {
                return@postDelayed
            }
            val retry = Button(activity).apply {
                text = "重試"
                setOnClickListener { channel.invokeMethod("retryUncover", null) }
            }
            val wrap = ViewGroup.LayoutParams.WRAP_CONTENT
            view.addView(retry, FrameLayout.LayoutParams(wrap, wrap, Gravity.CENTER))
        }, 1500L)
    }

    /** 夜讀自己打開別的畫面（選檔案、分享、瀏覽器、系統設定、辨識的密碼畫面）。 */
    fun markOwnExcursion() {
        ownExcursionAt = SystemClock.elapsedRealtime()
    }

    fun onPause() {
        foreground = false
        if (!protect) return
        // 閱讀器把狀態列、導覽列設成透明時，Android 13、14 會一併改掉交給系統
        // 的顏色；系統畫最近使用的卡片前重設成頁面底色。
        applyColors()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        // 分割畫面點另一邊時仍看得到夜讀，等視窗真的消失才蓋。
        if (!activity.isInMultiWindowMode || cover != null) showCover()
    }

    fun onResume() {
        foreground = true
        // 有實底時先等安全畫面，別在系統交接的空檔解除防截圖。
        cover?.let(::offerRetry) ?: allowScreenshots()
        // 沒用掉的記號不留給下一次離開。
        ownExcursionAt = 0L
        leaveReason = null
    }

    private fun allowScreenshots() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    /** 在 Flutter 收到「離開」之前呼叫，Dart 收到時問得到原因。 */
    fun onStop() {
        if (protect && cover == null) showCover()
        val sinceOwn = SystemClock.elapsedRealtime() - ownExcursionAt
        val interactive = (activity.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive
        leaveReason = when {
            ownExcursionAt != 0L && sinceOwn in 0..OWN_EXCURSION_WINDOW_MS -> "own"
            !interactive -> "screenOff"
            else -> "away"
        }
        ownExcursionAt = 0L
    }
}
