package com.fqapp.fqapp

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/** The Dart isolate owns the downloads. Activity recreation must not stop them. */
class LegadoCachePlugin : FlutterPlugin, ActivityAware, PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private var binding: ActivityPluginBinding? = null
    private var requested = false
    private var permissionResult: MethodChannel.Result? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        LegadoCacheService.initialize(context)
        channel = MethodChannel(binding.binaryMessenger, "fqapp/legado_cache")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotifications" -> requestNotifications(result)
                "update" -> {
                    val progress = LegadoCacheProgress.parse(call.arguments)
                    if (progress == null) {
                        result.error("BAD_ARGUMENT", "无效的书源缓存进度", null)
                    } else {
                        LegadoCacheService.update(context, channel, progress, result)
                    }
                }
                "stop" -> {
                    LegadoCacheService.stop(channel)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        LegadoCacheService.stop(channel)
        channel.setMethodCallHandler(null)
        onDetachedFromActivity()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        permissionResult?.success(false)
        permissionResult = null
    }

    // Ask only on an explicit user request. A denial hides the notification but
    // does not prevent a dataSync foreground service from doing its work.
    private fun requestNotifications(result: MethodChannel.Result) {
        val host = binding?.activity
        if (host == null || host.isFinishing || host.isDestroyed) {
            result.success(false)
        } else if (Build.VERSION.SDK_INT < 33 ||
            host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(NotificationManagerCompat.from(host).areNotificationsEnabled())
        } else if (requested) {
            result.success(false)
        } else {
            requested = true
            permissionResult = result
            try {
                host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_CODE)
            } catch (error: RuntimeException) {
                requested = false
                permissionResult = null
                result.error("PERMISSION_REQUEST_FAILED", error.message, null)
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        if (granted) LegadoCacheService.refresh(channel)
        permissionResult?.success(granted)
        permissionResult = null
        return true
    }

    private companion object {
        const val REQUEST_CODE = 7414
    }
}
