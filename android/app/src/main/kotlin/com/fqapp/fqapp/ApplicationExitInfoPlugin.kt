package com.fqapp.fqapp

import android.annotation.TargetApi
import android.app.ActivityManager
import android.content.Context
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/** A background platform queue keeps the system-service query off the UI thread. */
class ApplicationExitInfoPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        channel = MethodChannel(
            binding.binaryMessenger,
            "fqapp/application_exit_info",
            StandardMethodCodec.INSTANCE,
            binding.binaryMessenger.makeBackgroundTaskQueue(),
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "read") {
                    result.success(ApplicationExitHistory.read(context))
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}

internal object ApplicationExitHistory {
    const val LIMIT = 5

    fun read(context: Context, sdk: Int = Build.VERSION.SDK_INT): List<Map<String, Any?>> {
        if (sdk < Build.VERSION_CODES.R) return emptyList()
        return try {
            readSupported(context)
        } catch (_: Exception) {
            // Diagnostics must not break startup, including on vendor-modified systems.
            emptyList()
        }
    }

    @TargetApi(Build.VERSION_CODES.R)
    private fun readSupported(context: Context): List<Map<String, Any?>> {
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return emptyList()
        // Explicitly scope to our package; pid=0 includes our secondary processes.
        return manager.getHistoricalProcessExitReasons(context.packageName, 0, LIMIT)
            .take(LIMIT)
            .map { info ->
                mapOf(
                    "timestamp" to info.timestamp,
                    "reason" to info.reason,
                    "status" to info.status,
                    "importance" to info.importance,
                    // Android supplies KiB, sampled before death (0 means unavailable).
                    "pssKb" to info.pss,
                    "rssKb" to info.rss,
                    "pid" to info.pid,
                    "processName" to info.processName?.take(128),
                    "description" to info.description?.take(512),
                )
            }
    }
}
