package com.fqapp.fqapp

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Dynamic Android launcher icon switching via manifest `<activity-alias>`.
 * Always enables the target alias before disabling others so the package never
 * loses its LAUNCHER entry.
 */
class LauncherIconPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var context: Context? = null
    private var channel: MethodChannel? = null

    private val aliases = linkedMapOf(
        "default" to "com.fqapp.fqapp.LauncherDefault",
        "archive" to "com.fqapp.fqapp.LauncherArchive",
        "study" to "com.fqapp.fqapp.LauncherStudy",
        "minimal" to "com.fqapp.fqapp.LauncherMinimal",
    )

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/launcher_icon").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val appContext = context
        if (appContext == null) {
            result.error("NO_CONTEXT", "Application context unavailable", null)
            return
        }
        when (call.method) {
            "isSupported" -> result.success(true)
            "getIcon" -> result.success(currentIcon(appContext))
            "setIcon" -> {
                val requested = (call.arguments as? String)?.trim() ?: "default"
                val key = if (aliases.containsKey(requested)) requested else "default"
                result.success(applyIcon(appContext, key))
            }
            else -> result.notImplemented()
        }
    }

    private fun currentIcon(appContext: Context): String {
        val pm = appContext.packageManager
        for ((key, className) in aliases) {
            val state = pm.getComponentEnabledSetting(
                ComponentName(appContext.packageName, className),
            )
            if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                return key
            }
        }
        return "default"
    }

    private fun applyIcon(appContext: Context, targetKey: String): Boolean {
        val pm = appContext.packageManager
        val current = currentIcon(appContext)
        val targetClass = aliases[targetKey] ?: return false
        if (current == targetKey) {
            val targetState = pm.getComponentEnabledSetting(
                ComponentName(appContext.packageName, targetClass),
            )
            if (targetState == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (targetKey == "default" &&
                    targetState == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT)
            ) {
                return true
            }
        }
        return try {
            pm.setComponentEnabledSetting(
                ComponentName(appContext.packageName, targetClass),
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
            for ((key, className) in aliases) {
                if (key == targetKey) continue
                pm.setComponentEnabledSetting(
                    ComponentName(appContext.packageName, className),
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP,
                )
            }
            true
        } catch (_: Throwable) {
            false
        }
    }
}
