package com.fqapp.fqapp

import android.Manifest
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

/**
 * 平台导出通道（`fqapp/downloads`）：把文本文件（.txt/.md/.json）写入系统「下载」目录。
 *
 * Android 10（API 29）起走 `MediaStore.Downloads`：不需要任何存储权限，
 * 文件在文件管理器的「下载」里直接可见；API 29 之前没有免权限的公共目录写法，
 * 落到应用自己的外部目录并回报 `public = false`，让 Dart 侧说清文件到底在哪，
 * 而不是谎报已经写进「下载」。
 *
 * 大书正文（整本可能十几 MB）不落在主线程上：写入在单线程池里做，结果回主线程。
 */
class DownloadsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private var context: Context? = null
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/downloads")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.error("no_context", "导出通道未附着到引擎", null)
            return
        }
        when (call.method) {
            "saveText" -> {
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "book.txt")
                val bytes = call.argument<ByteArray>("bytes")
                    ?: call.argument<String>("text").orEmpty().toByteArray(Charsets.UTF_8)
                io.execute {
                    val answer = try {
                        save(ctx, fileName, bytes)
                    } catch (_: Exception) {
                        null
                    }
                    main.post {
                        if (answer == null) {
                            result.error("write_failed", "无法写入系统下载目录", null)
                        } else {
                            result.success(answer)
                        }
                    }
                }
            }
            "saveBytes" -> {
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "book.epub")
                val bytes = call.argument<ByteArray>("bytes")
                if (!fileName.endsWith(".epub", ignoreCase = true) || bytes == null || bytes.isEmpty()) {
                    result.error("invalid_argument", "EPUB 文件名或内容无效", null)
                    return
                }
                io.execute {
                    val answer = try {
                        saveBytes(ctx, fileName, bytes)
                    } catch (_: Exception) {
                        null
                    }
                    main.post {
                        if (answer == null) {
                            result.error("write_failed", "无法写入系统下载目录", null)
                        } else {
                            result.success(answer)
                        }
                    }
                }
            }
            "saveImage" -> {
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "comment_image.jpg")
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null || bytes.isEmpty()) {
                    result.error("invalid_argument", "图片内容为空", null)
                    return
                }
                val rawMime = call.argument<String>("mimeType")?.trim().orEmpty()
                val mimeType = if (rawMime.startsWith("image/")) rawMime else imageMimeTypeFor(fileName)
                io.execute {
                    var failureReason: String? = null
                    val answer = try {
                        saveImage(ctx, fileName, bytes, mimeType)
                    } catch (error: Exception) {
                        Log.w("DownloadsPlugin", "saveImage failed: ${error.javaClass.simpleName}: ${error.message}", error)
                        failureReason = "${error.javaClass.simpleName}: ${error.message}"
                        null
                    }
                    main.post {
                        if (answer == null) {
                            result.error("write_failed", "无法保存到系统相册", failureReason)
                        } else {
                            result.success(answer)
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun saveImage(
        ctx: Context,
        fileName: String,
        bytes: ByteArray,
        mimeType: String,
    ): Map<String, Any> {
        val albumName = "什锦铺"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return try {
                insertIntoMediaStoreImages(
                    ctx = ctx,
                    fileName = fileName,
                    bytes = bytes,
                    mimeType = mimeType,
                    relativePath = "${Environment.DIRECTORY_PICTURES}/$albumName",
                )
            } catch (primaryError: Exception) {
                Log.w(
                    "DownloadsPlugin",
                    "saveImage album subdir failed (${primaryError.javaClass.simpleName}: ${primaryError.message}); retrying root Pictures",
                    primaryError,
                )
                insertIntoMediaStoreImages(
                    ctx = ctx,
                    fileName = fileName,
                    bytes = bytes,
                    mimeType = mimeType,
                    relativePath = Environment.DIRECTORY_PICTURES,
                )
            }
        }

        val hasLegacyWrite = ctx.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
        if (hasLegacyWrite) {
            val pictures = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_PICTURES,
            )
            val albumDir = File(pictures, albumName).apply { mkdirs() }
            val file = uniqueFile(albumDir, fileName)
            file.writeBytes(bytes)
            MediaScannerConnection.scanFile(ctx, arrayOf(file.absolutePath), arrayOf(mimeType), null)
            return mapOf("path" to file.absolutePath, "public" to true)
        }

        val fallbackDir = ctx.getExternalFilesDir(Environment.DIRECTORY_PICTURES) ?: ctx.filesDir
        fallbackDir.mkdirs()
        val file = uniqueFile(fallbackDir, fileName)
        file.writeBytes(bytes)
        return mapOf("path" to file.absolutePath, "public" to false)
    }

    private fun insertIntoMediaStoreImages(
        ctx: Context,
        fileName: String,
        bytes: ByteArray,
        mimeType: String,
        relativePath: String,
    ): Map<String, Any> {
        val resolver = ctx.contentResolver
        val pending = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri: Uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, pending)
            ?: throw IOException("MediaStore 拒绝了图片条目")
        try {
            val out = resolver.openOutputStream(uri, "w")
                ?: throw IOException("无法打开相册输出流")
            out.use {
                it.write(bytes)
                it.flush()
            }
        } catch (error: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            throw error
        }
        resolver.update(
            uri,
            ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
            null,
            null,
        )
        val stored = displayName(resolver, uri) ?: fileName
        val externalRoot = Environment.getExternalStorageDirectory().absolutePath
        return mapOf(
            "path" to "$externalRoot/$relativePath/$stored",
            "uri" to uri.toString(),
            "public" to true,
        )
    }

    private fun uniqueFile(dir: File, fileName: String): File {
        var candidate = File(dir, fileName)
        if (!candidate.exists()) return candidate
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var index = 1
        while (candidate.exists()) {
            candidate = File(dir, "${stem}_$index$ext")
            index++
        }
        return candidate
    }

    private fun save(ctx: Context, fileName: String, bytes: ByteArray): Map<String, Any> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = ctx.contentResolver
            val pending = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeTypeFor(fileName))
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, pending)
                ?: throw IOException("MediaStore 拒绝了导出条目")
            try {
                val out = resolver.openOutputStream(uri, "w")
                    ?: throw IOException("无法打开导出目标")
                out.use {
                    it.write(bytes)
                    it.flush()
                }
            } catch (error: Exception) {
                // A half-written pending row would show up as a broken file.
                resolver.delete(uri, null, null)
                throw error
            }
            resolver.update(
                uri,
                ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                null,
                null,
            )
            // MediaStore 会为同名条目改名，所以回报的是登记后的真名。
            val stored = displayName(resolver, uri) ?: fileName
            val downloads = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS,
            )
            return mapOf(
                "path" to "${downloads.absolutePath}/$stored",
                "public" to true,
            )
        }

        val directory = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: ctx.filesDir
        val file = File(directory, fileName)
        file.writeBytes(bytes)
        return mapOf("path" to file.absolutePath, "public" to false)
    }

    /** Store a ZIP without text decoding; a failed MediaStore write is removed. */
    private fun saveBytes(ctx: Context, fileName: String, bytes: ByteArray): Map<String, Any> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = ctx.contentResolver
            val pending = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/epub+zip")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, pending)
                ?: throw IOException("MediaStore 拒绝了导出条目")
            try {
                val out = resolver.openOutputStream(uri, "w")
                    ?: throw IOException("无法打开导出目标")
                out.use {
                    it.write(bytes)
                    it.flush()
                }
                resolver.update(
                    uri,
                    ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                    null,
                    null,
                )
            } catch (error: Exception) {
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
                throw error
            }
            val stored = displayName(resolver, uri) ?: fileName
            val downloads = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS,
            )
            return mapOf(
                "path" to "${downloads.absolutePath}/$stored",
                "public" to true,
            )
        }

        val directory = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: ctx.filesDir
        val file = uniqueFile(directory, fileName)
        file.writeBytes(bytes)
        return mapOf("path" to file.absolutePath, "public" to false)
    }

    private fun displayName(resolver: ContentResolver, uri: Uri): String? = resolver.query(
        uri,
        arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
        null,
        null,
        null,
    )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }

    /** 根据扩展名给出匹配 MIME，避免 Android 10+ MediaStore 对 .json/.md 追加 .txt。 */
    private fun mimeTypeFor(fileName: String): String =
        when (fileName.substringAfterLast('.', "").lowercase()) {
            "json" -> "application/json"
            "md", "markdown" -> "text/markdown"
            else -> "text/plain"
        }

    private fun imageMimeTypeFor(fileName: String): String =
        when (fileName.substringAfterLast('.', "").lowercase()) {
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "heic", "heif" -> "image/heic"
            "avif" -> "image/avif"
            "bmp" -> "image/bmp"
            else -> "image/jpeg"
        }

    /** 兜底清洗：路径分隔符绝不能进 DISPLAY_NAME；Dart 侧已做过一次同名折叠。 */
    private fun sanitize(raw: String, fallback: String = "book.txt"): String {
        val name = raw.replace('/', '_').replace('\\', '_').trim()
        return name.ifEmpty { fallback }
    }
}
