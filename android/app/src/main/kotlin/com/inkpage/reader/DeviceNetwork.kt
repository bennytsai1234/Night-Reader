package com.inkpage.reader

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 手機有沒有網路（Dart 的 `DeviceNetwork`）：只在有人聽時向系統登記，系統有變
 * 才通知，不連任何網站。
 *
 * 看的是 VPN 以外、能上網際網路的網路：VPN 開著時底下的網路斷了，VPN 自己常常
 * 還在。有網路不代表連得上網站，需要登入的 Wi-Fi 與系統還沒驗證過的網路都算有。
 * 引擎比 Activity 活得久，登記跟著這個物件，不跟著 Activity。
 */
object DeviceNetwork {
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var callback: ConnectivityManager.NetworkCallback? = null

    /** 現在有的網路；值是資料通不通（行動網路訊號中斷時不通）。 */
    private val networks = mutableMapOf<Network, Boolean>()
    private var told: Boolean? = null

    fun install(context: Context, messenger: BinaryMessenger) {
        val manager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
        val channel = MethodChannel(messenger, "night_reader/device_network")
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "watch" -> result.success(watch(manager))
                "unwatch" -> {
                    unwatch(manager)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** 開始聽，傳回現在有沒有網路；查不到時是 null。 */
    private fun watch(manager: ConnectivityManager?): Boolean? {
        if (manager == null) return null
        if (callback != null) return told
        // 回呼不在主執行緒上，一律換回主執行緒才動狀態。
        val next = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = update { networks.putIfAbsent(network, true) }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) =
                update { networks[network] = flowing(capabilities) }

            override fun onLost(network: Network) = update { networks.remove(network) }

            private fun update(change: () -> Unit) {
                main.post {
                    if (callback !== this) return@post
                    change()
                    tell()
                }
            }
        }
        return try {
            // 登記時沒有網路就不會有回呼，先查一次現在有哪些。
            networks.clear()
            @Suppress("DEPRECATION")
            for (network in manager.allNetworks) {
                val capabilities = manager.getNetworkCapabilities(network) ?: continue
                if (reachesInternet(capabilities)) networks[network] = flowing(capabilities)
            }
            // 預設就不含 VPN。
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            manager.registerNetworkCallback(request, next)
            callback = next
            online().also { told = it }
        } catch (_: RuntimeException) {
            // 系統不給登記（登記太多、少數機型的權限錯誤）：當作查不到。
            networks.clear()
            null
        }
    }

    private fun unwatch(manager: ConnectivityManager?) {
        val current = callback ?: return
        callback = null
        told = null
        networks.clear()
        try {
            manager?.unregisterNetworkCallback(current)
        } catch (_: RuntimeException) {
            // 系統已經沒有這一筆。
        }
    }

    private fun tell() {
        val now = online()
        if (now == told) return
        told = now
        channel?.invokeMethod("changed", now)
    }

    private fun online() = networks.values.any { it }

    private fun reachesInternet(capabilities: NetworkCapabilities) =
        capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)

    private fun flowing(capabilities: NetworkCapabilities) =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.P ||
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
}
