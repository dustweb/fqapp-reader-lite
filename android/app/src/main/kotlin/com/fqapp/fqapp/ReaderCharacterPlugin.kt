package com.fqapp.fqapp

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Character marks intentionally have their own preference file. */
class ReaderCharacterPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/reader-characters")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val preferences = context.getSharedPreferences("read-character-marks", Context.MODE_PRIVATE)
        when (call.method) {
            "loadMarks" -> result.success(preferences.all)
            "saveMarks" -> {
                val values = call.arguments as? Map<*, *> ?: return result.error("invalid", "Expected mark settings", null)
                val editor = preferences.edit()
                for (key in keys) {
                    when (val value = values[key]) {
                        null -> editor.remove(key)
                        is Boolean -> editor.putBoolean(key, value)
                        is String -> editor.putString(key, value)
                        is Number -> if (key in floatKeys) editor.putFloat(key, value.toFloat()) else editor.putInt(key, value.toInt())
                        else -> return result.error("invalid", "Unsupported mark value: $key", null)
                    }
                }
                editor.apply()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        private val floatKeys = setOf("underlineWidth", "underlineOffset")
        private val keys = setOf(
            "mode", "underlineMode", "underlineWidth", "underlineOffset", "fontWeight", "isItalic",
            "nightFollowDay", "textColor", "bgColor", "underlineColor", "textColorNight",
            "bgColorNight", "underlineColorNight", "textColorNightMode", "bgColorNightMode",
            "underlineColorNightMode", "tapToOpenPortrait"
        )
    }
}
