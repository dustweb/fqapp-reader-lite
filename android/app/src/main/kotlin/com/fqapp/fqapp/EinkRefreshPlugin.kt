package com.fqapp.fqapp

import android.app.Activity
import android.content.Context
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 墨水屏厂商 EPD 刷新与模式切换插件（零厂商 SDK，纯反射探测与降级）。
 *
 * 通道 `fqapp/eink-refresh`：
 * - `getCapabilities`: 返回 `{driver, canFullRefresh, canFastMode, diagnostics}`
 * - `isSupported`: 兼容旧接口，等价于 `capabilities.canFullRefresh`
 * - `refresh` / `fullRefresh`: 触发一次厂商硬件全刷
 * - `setMode`: 切换刷新模式 (`system` / `full` / `fast`)
 * - `restore`: 退出阅读或切后台时恢复系统默认刷新模式
 */
class EinkRefreshPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private var context: Context? = null
    private var activity: Activity? = null
    private var methods: MethodChannel? = null
    private var driver: EpdDriver? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        runCatching { driver?.restore() }
        methods?.setMethodCallHandler(null)
        methods = null
        driver = null
        activity = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        runCatching { driver?.restore() }
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val resolved = resolveDriver()
        if (resolved == null) {
            result.error("NO_CONTEXT", "Plugin is not attached", null)
            return
        }
        handleCall(call, result, resolved)
    }

    private fun resolveDriver(): EpdDriver? {
        driver?.let { return it }
        val appContext = context ?: return null
        val env = AndroidEpdEnvironment(appContext) { activity }
        val probed = EpdDriverProber.probe(env)
        driver = probed
        runCatching {
            Log.i(TAG, "EPD probe: ${probed.capabilities.diagnostics}")
        }
        return probed
    }

    companion object {
        const val CHANNEL_NAME = "fqapp/eink-refresh"
        private const val TAG = "EinkRefreshPlugin"

        internal fun handleCall(
            call: MethodCall,
            result: MethodChannel.Result,
            driver: EpdDriver,
        ) {
            when (call.method) {
                "isSupported" -> result.success(driver.capabilities.canFullRefresh)
                "getCapabilities" -> result.success(driver.capabilities.toChannelMap())
                "refresh", "fullRefresh" -> result.success(driver.fullRefresh())
                "setMode" -> {
                    val mode = EpdRefreshMode.fromWireName(call.arguments as? String)
                    if (mode == null) {
                        result.error(
                            "BAD_ARGUMENT",
                            "Expected mode in [system, full, fast]",
                            null,
                        )
                    } else {
                        result.success(driver.setMode(mode))
                    }
                }
                "restore" -> result.success(driver.restore())
                else -> result.notImplemented()
            }
        }
    }
}
