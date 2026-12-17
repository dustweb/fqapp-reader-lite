package com.fqapp.fqapp

import android.app.Activity
import android.content.Context
import android.os.Build
import android.view.View
import java.lang.reflect.Method
import java.lang.reflect.Modifier

internal enum class EpdRefreshMode(val wireName: String) {
    SYSTEM("system"),
    FULL("full"),
    FAST("fast");

    companion object {
        fun fromWireName(raw: String?): EpdRefreshMode? =
            values().firstOrNull { it.wireName == raw }
    }
}

internal data class EpdCapabilities(
    val driver: String,
    val canFullRefresh: Boolean,
    val canFastMode: Boolean,
    val diagnostics: String,
) {
    fun toChannelMap(): Map<String, Any> = mapOf(
        "driver" to driver,
        "canFullRefresh" to canFullRefresh,
        "canFastMode" to canFastMode,
        "diagnostics" to diagnostics,
    )
}

internal interface EpdEnvironment {
    val packageName: String
    val deviceSummary: String
    fun loadClass(name: String): Class<*>?
    fun getSystemService(name: String): Any?
    fun viewClass(): Class<*>
    fun decorView(): Any?
    fun viewSize(): Pair<Int, Int>? = (decorView() as? View)?.let { it.width to it.height }
}

internal class AndroidEpdEnvironment(
    private val context: Context,
    private val activityProvider: () -> Activity?,
) : EpdEnvironment {
    override val packageName: String
        get() = context.packageName

    override val deviceSummary: String
        get() = "${Build.MANUFACTURER}/${Build.BRAND}/${Build.MODEL}/" +
            "${Build.HARDWARE} sdk=${Build.VERSION.SDK_INT}"

    override fun loadClass(name: String): Class<*>? =
        runCatching { Class.forName(name) }.getOrNull()

    override fun getSystemService(name: String): Any? =
        runCatching { context.getSystemService(name) }.getOrNull()

    override fun viewClass(): Class<*> = View::class.java

    override fun decorView(): Any? =
        runCatching { activityProvider()?.window?.decorView }.getOrNull()
}

internal interface EpdDriver {
    val capabilities: EpdCapabilities
    fun fullRefresh(): Boolean
    fun setMode(mode: EpdRefreshMode): Boolean
    fun restore(): Boolean
}

internal object EpdDriverProber {
    private val objectMethodNames = setOf(
        "equals",
        "getClass",
        "hashCode",
        "notify",
        "notifyAll",
        "toString",
        "wait",
    )

    fun probe(env: EpdEnvironment): EpdDriver {
        val notes = mutableListOf<String>()
        probeHisense(env, notes)?.let { return it }
        probeOnyx(env, notes)?.let { return it }
        probeGenericEink(env, notes)?.let { return it }
        val suffix = if (notes.isEmpty()) "no vendor EPD service" else notes.joinToString("; ")
        return NoopEpdDriver(
            diagnostics = "device=${env.deviceSummary}; driver=none; $suffix",
        )
    }

    private fun probeHisense(env: EpdEnvironment, notes: MutableList<String>): EpdDriver? {
        val service = env.getSystemService("epd")
        val managerClass = env.loadClass("com.hmct.epd.EpdManager")
        val forceClear = managerClass?.let { findMethod(it, "forceClear") }
        if (service != null && forceClear != null && managerClass.isInstance(service)) {
            val methods = summarizeMethods(managerClass)
            return HisenseEpdDriver(
                env = env,
                forceClearMethod = forceClear,
                diagnostics = "device=${env.deviceSummary}; driver=hisense; " +
                    "service=${service.javaClass.name}; methods=[$methods]",
            )
        }
        if (service != null) {
            val methods = summarizeMethods(service.javaClass)
            notes += "epdService=${service.javaClass.name} (forceClear unavailable; methods=[$methods])"
        }
        return null
    }

    private fun probeOnyx(env: EpdEnvironment, notes: MutableList<String>): EpdDriver? {
        val viewClass = env.viewClass()
        val helperClass = env.loadClass("android.onyx.ViewUpdateHelper")
        val gcMode = helperClass?.let { resolveOnyxGcMode(it) }

        val fullAction = resolveOnyxFullRefresh(viewClass, gcMode)
        val fastAction = resolveOnyxFastMode(viewClass)
        if (fullAction == null && fastAction == null) {
            if (helperClass != null) {
                notes += "onyxHelper=${helperClass.name} (no View EPD method)"
            }
            return null
        }

        val fullName = fullAction?.label ?: "none"
        val fastName = fastAction?.label ?: "none"
        return OnyxEpdDriver(
            env = env,
            fullAction = fullAction,
            fastAction = fastAction,
            diagnostics = "device=${env.deviceSummary}; driver=onyx; " +
                "full=$fullName; fast=$fastName; gcMode=${gcMode ?: "null"}",
        )
    }

    private fun resolveOnyxGcMode(helperClass: Class<*>): Int? {
        val regional = readStaticInt(helperClass, "EINK_AUTO_MODE_REGIONAL") ?: 0
        val wait = readStaticInt(helperClass, "EINK_WAIT_MODE_WAIT") ?: 0
        val gc16 = readStaticInt(helperClass, "EINK_WAVEFORM_MODE_GC16") ?: return null
        val full = readStaticInt(helperClass, "EINK_UPDATE_MODE_FULL") ?: return null
        val combined = regional or wait or gc16 or full
        return if (combined != 0) combined else null
    }

    private fun resolveOnyxFullRefresh(
        viewClass: Class<*>,
        gcMode: Int?,
    ): OnyxFullAction? {
        val intType = Int::class.javaPrimitiveType!!
        if (gcMode != null) {
            findMethod(viewClass, "repaintEverything", intType)?.let {
                return OnyxFullAction("repaintEverything(int)", it, gcMode)
            }
            findMethod(viewClass, "refreshScreen", intType, intType, intType, intType, intType)?.let {
                return OnyxFullAction("refreshScreen(region,mode)", it, gcMode)
            }
        }
        findMethod(viewClass, "repaintEverything")?.let {
            return OnyxFullAction("repaintEverything()", it, null)
        }
        findMethod(viewClass, "refreshScreen")?.let {
            return OnyxFullAction("refreshScreen()", it, null)
        }
        if (gcMode != null) {
            findMethod(viewClass, "invalidate", intType)?.let {
                return OnyxFullAction("invalidate(int)", it, gcMode)
            }
        }
        return null
    }

    private fun resolveOnyxFastMode(viewClass: Class<*>): OnyxFastAction? {
        val applyFast = findMethod(
            viewClass,
            "applyApplicationFastMode",
            String::class.java,
            Boolean::class.javaPrimitiveType!!,
            Boolean::class.javaPrimitiveType!!,
        )
        if (applyFast != null) {
            return OnyxFastAction.AppFastMode(applyFast)
        }
        val enableA2 = findMethod(viewClass, "enableA2")
        val disableA2 = findMethod(viewClass, "disableA2")
        if (enableA2 != null && disableA2 != null) {
            return OnyxFastAction.ViewA2(enableA2, disableA2)
        }
        return null
    }

    private fun probeGenericEink(env: EpdEnvironment, notes: MutableList<String>): EpdDriver? {
        val service = env.getSystemService("eink") ?: return null
        val serviceClass = service.javaClass
        val methods = summarizeMethods(serviceClass)
        val currentMode = findMethod(serviceClass, "getMode")?.let { getter ->
            runCatching { getter.invoke(service) as? Number }.getOrNull()
        }
        val modeNote = currentMode?.let { "currentMode=$it; " } ?: ""

        val sendOneFullFrame = findMethod(serviceClass, "sendOneFullFrame")
        if (sendOneFullFrame != null) {
            return GenericEinkServiceDriver(
                env = env,
                fullFrameMethod = sendOneFullFrame,
                diagnostics = "device=${env.deviceSummary}; driver=eink-service; " +
                    "service=${serviceClass.name}; ${modeNote}full=sendOneFullFrame(); " +
                    "fast=unmapped; methods=[$methods]",
            )
        }

        notes += "einkService=${serviceClass.name} (${modeNote}sendOneFullFrame missing; methods=[$methods])"
        return null
    }

    private fun findMethod(
        clazz: Class<*>,
        name: String,
        vararg params: Class<*>,
    ): Method? = runCatching { clazz.getMethod(name, *params) }.getOrNull()

    private fun readStaticInt(clazz: Class<*>, fieldName: String): Int? =
        runCatching { clazz.getField(fieldName).getInt(null) }.getOrNull()

    private fun summarizeMethods(clazz: Class<*>): String =
        runCatching {
            clazz.methods
                .asSequence()
                .filter { it.name !in objectMethodNames }
                .map { "${it.name}(${it.parameterTypes.size})" }
                .distinct()
                .sorted()
                .take(30)
                .joinToString(",")
        }.getOrDefault("")
}

private fun Method.invokeEpd(receiver: Any?, vararg args: Any): Boolean = runCatching {
    val target = if (Modifier.isStatic(modifiers)) null else receiver ?: return false
    invoke(target, *args) != false
}.getOrDefault(false)

private class HisenseEpdDriver(
    private val env: EpdEnvironment,
    private val forceClearMethod: Method,
    diagnostics: String,
) : EpdDriver {
    override val capabilities = EpdCapabilities(
        driver = "hisense",
        canFullRefresh = true,
        canFastMode = false,
        diagnostics = diagnostics,
    )

    override fun fullRefresh(): Boolean = forceClearMethod.invokeEpd(env.getSystemService("epd"))

    override fun setMode(mode: EpdRefreshMode): Boolean = when (mode) {
        EpdRefreshMode.SYSTEM, EpdRefreshMode.FULL -> true
        EpdRefreshMode.FAST -> false
    }

    override fun restore(): Boolean = true
}

internal class OnyxFullAction(
    val label: String,
    private val method: Method,
    private val modeArg: Int?,
) {
    fun invoke(env: EpdEnvironment): Boolean {
        val view = env.decorView()
        if (modeArg == null) return method.invokeEpd(view)
        if (method.parameterTypes.size == 1) return method.invokeEpd(view, modeArg)
        val (width, height) = env.viewSize() ?: return false
        return width > 0 && height > 0 && method.invokeEpd(view, 0, 0, width, height, modeArg)
    }
}

internal sealed class OnyxFastAction(val label: String) {
    abstract fun setEnabled(enabled: Boolean, packageName: String, decorView: Any?): Boolean

    class AppFastMode(
        private val method: Method,
    ) : OnyxFastAction("applyApplicationFastMode(String,boolean,boolean)") {
        override fun setEnabled(enabled: Boolean, packageName: String, decorView: Any?): Boolean =
            method.invokeEpd(decorView, packageName, enabled, true)
    }

    class ViewA2(
        private val enableMethod: Method,
        private val disableMethod: Method,
    ) : OnyxFastAction("enableA2()/disableA2()") {
        override fun setEnabled(enabled: Boolean, packageName: String, decorView: Any?): Boolean =
            (if (enabled) enableMethod else disableMethod).invokeEpd(decorView)
    }
}

private class OnyxEpdDriver(
    private val env: EpdEnvironment,
    private val fullAction: OnyxFullAction?,
    private val fastAction: OnyxFastAction?,
    diagnostics: String,
) : EpdDriver {
    private var fastModeActive = false

    override val capabilities = EpdCapabilities(
        driver = "onyx",
        canFullRefresh = fullAction != null,
        canFastMode = fastAction != null,
        diagnostics = diagnostics,
    )

    override fun fullRefresh(): Boolean =
        fullAction?.invoke(env) ?: false

    override fun setMode(mode: EpdRefreshMode): Boolean = when (mode) {
        EpdRefreshMode.SYSTEM -> restore()
        EpdRefreshMode.FULL -> fullAction != null && restore()
        EpdRefreshMode.FAST -> {
            val action = fastAction ?: return false
            val ok = action.setEnabled(true, env.packageName, env.decorView())
            if (ok) fastModeActive = true
            ok
        }
    }

    override fun restore(): Boolean {
        if (!fastModeActive) return true
        val action = fastAction ?: return false
        val ok = action.setEnabled(false, env.packageName, env.decorView())
        if (ok) fastModeActive = false
        return ok
    }
}

private class GenericEinkServiceDriver(
    private val env: EpdEnvironment,
    private val fullFrameMethod: Method,
    diagnostics: String,
) : EpdDriver {
    override val capabilities = EpdCapabilities(
        driver = "eink-service",
        canFullRefresh = true,
        canFastMode = false,
        diagnostics = diagnostics,
    )

    override fun fullRefresh(): Boolean = fullFrameMethod.invokeEpd(env.getSystemService("eink"))

    override fun setMode(mode: EpdRefreshMode): Boolean = when (mode) {
        EpdRefreshMode.SYSTEM, EpdRefreshMode.FULL -> true
        EpdRefreshMode.FAST -> false
    }

    override fun restore(): Boolean = true
}

private class NoopEpdDriver(
    diagnostics: String,
) : EpdDriver {
    override val capabilities = EpdCapabilities(
        driver = "none",
        canFullRefresh = false,
        canFastMode = false,
        diagnostics = diagnostics,
    )

    override fun fullRefresh(): Boolean = false

    override fun setMode(mode: EpdRefreshMode): Boolean = mode == EpdRefreshMode.SYSTEM

    override fun restore(): Boolean = true
}
