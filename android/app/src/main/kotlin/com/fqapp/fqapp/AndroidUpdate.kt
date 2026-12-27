package com.fqapp.fqapp

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.FutureTask
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile

// Same certificate pinned by android-apk.yml. Never rely on a proxy for identity.
private const val signer = "e8471cd8a935fd71fd8197355b5558d245449d5bc8294f60f88616f60451c550"
private const val installPermissionRequest = 0x6492
private const val permissionStateKey = "fqapp.update.permission"

@Suppress("DEPRECATION")
private fun PackageInfo.official(): Boolean {
    val signatures = if (Build.VERSION.SDK_INT >= 28) signingInfo?.apkContentsSigners else this.signatures
    val certificate = signatures?.singleOrNull() ?: return false
    val digest = MessageDigest.getInstance("SHA-256").digest(certificate.toByteArray())
    return packageName == "com.fqapp.fqapp" && digest.joinToString("") { "%02x".format(it) } == signer
}

@Suppress("DEPRECATION")
private fun PackageInfo.code() = if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()

@Suppress("DEPRECATION")
internal class AndroidUpdate(private val activity: Activity, messenger: BinaryMessenger) {
    private val pm = activity.packageManager
    private val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
    private val channel = MethodChannel(messenger, "fqapp/android_update")
    private val storage = ThreadPoolExecutor(0, 1, 15, TimeUnit.SECONDS, SynchronousQueue())
    private val worker = ThreadPoolExecutor(0, 1, 15, TimeUnit.SECONDS, SynchronousQueue())
    // A blocked archive parser must not queue identity queries or unbounded retries.
    private val installs = ThreadPoolExecutor(0, 2, 15, TimeUnit.SECONDS, SynchronousQueue())
    private class Pending(val id: Long, val task: FutureTask<Unit>, val result: MethodChannel.Result)
    @Volatile private var pending: Pending? = null
    private var verifiedForPermission: Bundle? = null
    private var awaitingSettings: Bundle? = null
    private var returnedInstall: Bundle? = null
    private var permission: MethodChannel.Result? = null

    private class InvalidApk(val reason: String, message: String) : Exception(message)

    // The user can spend an arbitrary amount of time in Settings. Another
    // signed preview can share this versionCode, so recheck the selected
    // bytes under the cache lease on every hand-off, including retries.
    private fun verifyDownload(apk: File, call: MethodCall, deadline: Long) {
        val size = call.argument<Number>("bytes")?.toLong()
        val expected = call.argument<String>("sha256")
        fun changed(): Nothing = throw InvalidApk("INTEGRITY", "安装包内容已变化，请重新下载。")
        if (size == null || size !in 1L..512L * 1024 * 1024 || size != apk.length() || expected == null) changed()
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(128 * 1024)
        apk.inputStream().use { input ->
            var remaining = size
            while (remaining > 0) {
                if (Thread.currentThread().isInterrupted || SystemClock.elapsedRealtime() >= deadline) {
                    throw InvalidApk("TIMEOUT", "安装准备超时，请重试。")
                }
                val count = input.read(buffer)
                if (count <= 0 || count > remaining) changed()
                digest.update(buffer, 0, count)
                remaining -= count
            }
            if (input.read() != -1) changed()
        }
        if (digest.digest().joinToString("") { "%02x".format(it) } != expected) changed()
    }

    private fun cancelInstall() {
        verifiedForPermission = null
        returnedInstall = null
        awaitingSettings = null
        permission?.success(false)
        permission = null
        val request = pending ?: return
        pending = null
        request.task.cancel(true)
        request.result.error("CANCELLED", "已取消安装。", null)
    }

    // A PIN screen can have window focus after resume. Invalidate the old
    // verification on the main thread before that can happen. Opening Settings
    // also stops the activity, so keep requests already handed to Android.
    fun onStop() {
        verifiedForPermission = null
        if (pending != null) cancelInstall()
    }

    fun close() {
        cancelInstall()
        channel.setMethodCallHandler(null)
        installs.shutdownNow()
        storage.shutdownNow()
        worker.shutdownNow()
    }

    init {
        channel.setMethodCallHandler(::handle)
    }

    // Android may kill the process when REQUEST_INSTALL_PACKAGES changes.
    // Save only the verified request in this task's state, never in an intent
    // or permanent preferences. Restoration still requires the Settings result.
    fun saveState(state: Bundle) {
        awaitingSettings?.let { state.putBundle(permissionStateKey, it) }
    }

    fun restoreState(state: Bundle?) {
        awaitingSettings = state?.getBundle(permissionStateKey)
    }

    // Settings does not reliably report RESULT_OK. Check the actual grant
    // only when our own request returns, never on an unrelated app resume.
    fun onActivityResult(requestCode: Int) {
        if (requestCode != installPermissionRequest) return
        val verified = awaitingSettings ?: return
        awaitingSettings = null
        val result = permission
        permission = null
        val granted = Build.VERSION.SDK_INT >= 26 &&
            runCatching { pm.canRequestPackageInstalls() }.getOrDefault(false)
        if (result != null) {
            result.success(granted)
        } else if (granted) {
            returnedInstall = verified
        }
    }

    private fun requestPermission(token: Long?, result: MethodChannel.Result) {
        if (token == null || token != verifiedForPermission?.getLong("operationId") || pending != null || permission != null ||
            activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus()) {
            result.error("BACKGROUND", "请返回应用后重试安装。", null)
            return
        }
        try {
            if (Build.VERSION.SDK_INT < 26 || pm.canRequestPackageInstalls()) {
                verifiedForPermission = null
                result.success(true)
                return
            }
            awaitingSettings = verifiedForPermission
            verifiedForPermission = null
            permission = result
            val settings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
            activity.startActivityForResult(settings, installPermissionRequest)
        } catch (_: Exception) {
            permission = null
            awaitingSettings = null
            verifiedForPermission = null
            result.error("INSTALL", "无法打开安装授权页面。", null)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "takeReturnedInstall") {
            val saved = returnedInstall
            returnedInstall = null
            if (saved != null && SystemClock.elapsedRealtime() - saved.getLong("time") in 0L..600_000L) {
                result.success(saved.keySet().associateWith { saved.get(it) })
            } else {
                result.success(null)
            }
            return
        }
        if (call.method == "availableBytes") {
            try {
                storage.execute {
                    val bytes = runCatching { activity.cacheDir.usableSpace }.getOrNull()
                    activity.runOnUiThread { if (!worker.isShutdown) result.success(bytes) }
                }
            } catch (_: RejectedExecutionException) {
                result.success(null)
            }
            return
        }
        val token = call.argument<Number>("operationId")?.toLong()
        if (call.method == "requestInstallPermission") {
            requestPermission(token, result)
            return
        }
        if (call.method == "cancelInstall") {
            if (token != null && (token == pending?.id || token == verifiedForPermission?.getLong("operationId") ||
                    token == awaitingSettings?.getLong("operationId"))) {
                cancelInstall()
            }
            result.success(null)
            return
        }
        if (call.method != "identity" && call.method != "install") {
            result.notImplemented()
            return
        }
        if (call.method == "install") {
            if (token == null || token <= 0L) {
                result.error("INVALID", "缺少安装请求编号。", null)
                return
            }
            cancelInstall()
        }
        val deadline = SystemClock.elapsedRealtime() + 15_000L
        val task = FutureTask<Unit> {
            var acquired: File? = null
            try {
                if (SystemClock.elapsedRealtime() >= deadline) throw InvalidApk("TIMEOUT", "请求超时，请重试。")
                val local = pm.getPackageInfo(activity.packageName, flags)
                if (call.method == "identity") {
                    val enabled = pm.resolveContentProvider("${activity.packageName}.updates", 0) != null
                    val data = mapOf("official" to (enabled && local.official()), "version" to local.versionName, "code" to local.code())
                    activity.runOnUiThread { if (!worker.isShutdown) result.success(data) }
                    return@FutureTask
                }
                val directory = File(activity.cacheDir, "apk-updates").canonicalFile
                val apk = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                if (pending?.result !== result || SystemClock.elapsedRealtime() >= deadline) {
                    throw InvalidApk("TIMEOUT", "安装准备超时，请重试。")
                }
                if (apk.parentFile != directory || apk.extension != "apk" || !local.official() ||
                    pm.resolveContentProvider("${activity.packageName}.updates", 0) == null) {
                    throw InvalidApk("PACKAGE", "应用身份或安装路径不符。")
                }
                // Publish ownership before checking Dart's deletion marker. A
                // concurrent evictor publishes its marker before scanning leases.
                val leases = File(directory, "${apk.name}.leases")
                leases.mkdirs()
                val lease = File(leases, "$token.lease")
                if (!lease.createNewFile()) throw InvalidApk("BUSY", "请稍后重试。")
                acquired = lease
                if (File(directory, "${apk.name}.deleting").exists()) {
                    throw InvalidApk("BUSY", "缓存正在清理，请稍后重试。")
                }
                if (!apk.isFile) throw InvalidApk("MISSING", "缓存已清理，请重新下载。")
                // Hashing is cancellable. Give it a separate budget without
                // extending the 15s limit on Android's archive parser and UI.
                val started = SystemClock.elapsedRealtime()
                if (started >= deadline) throw InvalidApk("TIMEOUT", "安装准备超时，请重试。")
                val verifyUntil = started + 120_000L
                verifyDownload(apk, call, verifyUntil)
                val finished = SystemClock.elapsedRealtime()
                if (pending?.result !== result || finished >= verifyUntil) {
                    throw InvalidApk("TIMEOUT", "安装准备超时，请重试。")
                }
                val handoffDeadline = deadline + (finished - started)
                val remote = pm.getPackageArchiveInfo(apk.path, flags)
                    ?: throw InvalidApk("PARSE", "无法解析安装包，请重新下载。")
                val expected = call.argument<Number>("code")?.toLong()
                if (remote.packageName != local.packageName) throw InvalidApk("PACKAGE", "安装包名称不符。")
                if (!remote.official()) throw InvalidApk("SIGNATURE", "签名与官方应用不符。")
                if (remote.code() < local.code() || remote.code() != expected ||
                    remote.versionName != call.argument<String>("version")) {
                    throw InvalidApk("VERSION", "安装包版本不符，请直连重新检查。")
                }
                val abi = requireNotNull(call.argument<String>("abi"))
                if (abi !in Build.SUPPORTED_ABIS || ZipFile(apk).use { it.getEntry("lib/$abi/libapp.so") == null }) {
                    throw InvalidApk("ABI", "安装包架构与设备不符。")
                }
                if (pending?.result !== result) {
                    lease.delete()
                    return@FutureTask
                }
                val needsPermission = Build.VERSION.SDK_INT >= 26 && !pm.canRequestPackageInstalls()
                activity.runOnUiThread {
                    if (pending?.result !== result) {
                        lease.delete()
                        return@runOnUiThread
                    }
                    pending = null
                    if (SystemClock.elapsedRealtime() >= handoffDeadline) {
                        lease.delete()
                        result.error("TIMEOUT", "安装准备超时，请重试。", null)
                        return@runOnUiThread
                    }
                    try {
                        check(!activity.isFinishing && !activity.isDestroyed)
                        if (!activity.hasWindowFocus()) {
                            lease.delete()
                            result.error("BACKGROUND", "请返回应用后重试安装。", null)
                            return@runOnUiThread
                        }
                        if (needsPermission) {
                            lease.delete()
                            verifiedForPermission = Bundle().apply {
                                putLong("operationId", requireNotNull(token))
                                putLong("time", SystemClock.elapsedRealtime())
                                putString("path", apk.path)
                                putString("sha256", call.argument<String>("sha256"))
                                putLong("bytes", requireNotNull(call.argument<Number>("bytes")).toLong())
                                putString("version", remote.versionName)
                                putLong("code", remote.code())
                                putString("abi", abi)
                                putBoolean("preview", call.argument<Boolean>("preview") == true)
                            }
                            result.success(false)
                        } else {
                            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
                            activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            })
                            result.success(true)
                        }
                    } catch (_: Exception) {
                        lease.delete()
                        result.error("INSTALL", "无法打开系统安装器或授权页面", null)
                    }
                }
            } catch (error: Exception) {
                acquired?.delete()
                activity.runOnUiThread {
                    if (call.method == "install") {
                        if (pending?.result !== result) return@runOnUiThread
                        pending = null
                    }
                    if (!worker.isShutdown) {
                        val invalid = error as? InvalidApk
                        result.error(invalid?.reason ?: "IO", invalid?.message ?: "读取失败，请重试。", null)
                    }
                }
            }
        }
        try {
            if (call.method == "identity") {
                worker.execute(task)
            } else {
                pending = Pending(requireNotNull(token), task, result)
                installs.execute(task)
            }
        } catch (_: RejectedExecutionException) {
            if (pending?.result === result) pending = null
            result.error("BUSY", "系统仍在处理安装包，请稍后重试。", null)
        }
    }
}
