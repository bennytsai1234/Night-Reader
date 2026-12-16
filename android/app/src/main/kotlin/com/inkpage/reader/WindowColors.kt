package com.inkpage.reader

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import io.flutter.plugin.common.MethodCall

/** 系統開場用資源名。接手的視窗、保護預覽與遮罩用含對比的實際頁色。 */
internal data class WindowColors(val mode: String, val light: Int, val dark: Int) {
    private fun background(configuration: Configuration): Int {
        val night = configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return when (mode) {
            "light" -> light
            "dark" -> dark
            else -> if (night == Configuration.UI_MODE_NIGHT_YES) dark else light
        }
    }

    fun applyTo(activity: Activity): Int {
        val color = background(activity.resources.configuration)
        activity.window.setBackgroundDrawable(ColorDrawable(color))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // 仍由系統決定是否採用。Flutter 後續更新的是標題和主色，背景另設。
            // 最近使用的卡片與切回來的那一瞬間由系統照這組顏色畫，狀態列與
            // 導覽列沒設就用佈景預設的黑色，蓋住畫面時頂端會多一條黑。
            activity.setTaskDescription(
                ActivityManager.TaskDescription.Builder()
                    .setLabel(activity.applicationInfo.loadLabel(activity.packageManager).toString())
                    .setPrimaryColor(color)
                    .setBackgroundColor(color)
                    .setStatusBarColor(color)
                    .setNavigationBarColor(color)
                    .build(),
            )
        }
        return color
    }

    fun save(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("mode", mode)
            .putInt("light", light)
            .putInt("dark", dark)
            .apply()
    }

    companion object {
        private const val PREFS = "launch_colors"

        fun load(context: Context): WindowColors {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            return WindowColors(
                prefs.getString("mode", null) ?: "dark",
                prefs.getInt("light", Color.BLACK),
                prefs.getInt("dark", Color.BLACK),
            )
        }

        fun from(call: MethodCall): WindowColors? {
            val mode = call.argument<String>("mode") ?: return null
            val light = call.argument<Number>("lightColor")?.toInt() ?: return null
            val dark = call.argument<Number>("darkColor")?.toInt() ?: return null
            if (Color.alpha(light) != 255 || Color.alpha(dark) != 255) return null
            return WindowColors(mode, light, dark)
        }
    }
}
