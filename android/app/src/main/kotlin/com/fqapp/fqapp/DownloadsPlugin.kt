package com.fqapp.fqapp

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.Executors

private const val MAX_EPUB_BYTES = 128L * 1024 * 1024
private val epubExportDirectory = Regex("epub-export-[A-Za-z0-9_-]+")

// Android 7 has no java.nio.file and its canonicalFile already follows links.
// The Windows JVM reports SDK_INT 0 and needs toRealPath for reparse points.
private fun resolvedEpubFile(file: File): File =
    if (Build.VERSION.SDK_INT in 1..25) file.canonicalFile else realEpubFile(file)

@Suppress("NewApi")
private fun realEpubFile(file: File): File = file.toPath().toRealPath().toFile()

// Validate the source before creating a Downloads row or SAF document. Keep the
// input open while picking the output stream so a later lookup cannot switch files.
internal fun <T> withEpubExport(
    cacheDir: File,
    fileName: String,
    arguments: Map<*, *>,
    save: ((OutputStream) -> Unit) -> T,
): T? {
    if (!fileName.endsWith(".epub", ignoreCase = true)) return null
    if ("bytes" in arguments) {
        val bytes = arguments["bytes"] as? ByteArray ?: return null
        if ("sourcePath" in arguments || "size" in arguments || bytes.size.toLong() !in 1L..MAX_EPUB_BYTES) return null
        return save { it.write(bytes) }
    }
    val expected = when (val size = arguments["size"]) {
        is Int -> size.toLong()
        is Long -> size
        else -> return null
    }
    if (expected !in 1L..MAX_EPUB_BYTES) return null
    val input = File(arguments["sourcePath"] as? String ?: return null)
    val folder = input.parentFile ?: return null
    if (folder.parentFile != cacheDir || !epubExportDirectory.matches(folder.name) || input.name != "book.epub") {
        return null
    }
    if (!input.isFile) return null
    val source = resolvedEpubFile(input)
    if (source != resolvedEpubFile(cacheDir).resolve(folder.name).resolve("book.epub")) return null
    return source.inputStream().use { stream ->
        if (stream.channel.size() != expected) return null
        save { output ->
            if (stream.channel.size() != expected || stream.copyTo(output, 128 * 1024) != expected) {
                throw IOException("EPUB 临时文件已变更")
            }
        }
    }
}

/**
 * 平台导出通道（`fqapp/downloads`）：把文本、EPUB 和已缓存媒体 写入系统「下载」目录
 * 或用户通过 SAF 选择的自定义导出目录，并提供目录选择与文件打开能力。
 *
 * Android 10（API 29）起默认走 `MediaStore.Downloads`：不需要任何存储权限，
 * 文件在文件管理器的「下载」里直接可见；自定义目录走 SAF `ACTION_OPEN_DOCUMENT_TREE`
 * 持久化授权并通过 `DocumentsContract.createDocument` 写入。
 *
 * 大书正文（整本可能十几 MB）不落在主线程上：写入在单线程池里做，结果回主线程。
 */
class DownloadsPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private class DirectoryUnavailableException(message: String) : IOException(message)

    private lateinit var channel: MethodChannel
    private var context: Context? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var pendingPickerToken: Int? = null
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/downloads")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cancelPendingPicker("应用已关闭")
        channel.setMethodCallHandler(null)
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding = null
    }

    override fun onDetachedFromActivity() {
        cancelPendingPicker("应用窗口已关闭")
        activityBinding = null
    }

    private fun cancelPendingPicker(reason: String) {
        val token = pendingPickerToken
        pendingPickerToken = null
        DocumentPickerBridge.cancel(token)
        val pending = pendingDirectoryResult
        pendingDirectoryResult = null
        pending?.error("cancelled", reason, null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.error("no_context", "导出通道未附着到引擎", null)
            return
        }
        when (call.method) {
            "getDefaultExportDirectory" -> {
                val path = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_DOWNLOADS,
                    ).absolutePath
                } else {
                    (ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: ctx.filesDir)
                        .absolutePath
                }
                result.success(path)
            }
            "pickExportDirectory" -> pickExportDirectory(ctx, result)
            "releaseExportDirectory" -> {
                val rawUri = call.argument<String>("uri")?.trim().orEmpty()
                if (rawUri.isEmpty()) {
                    result.success(null)
                    return
                }
                io.execute {
                    runCatching {
                        LocalBookGrants.get(ctx).releaseExport(Uri.parse(rawUri))
                    }.onFailure { Log.w("DownloadsPlugin", "Could not release export directory", it) }
                    main.post { result.success(null) }
                }
            }
            "openFile" -> openFile(ctx, call, result)
            "saveMediaFile" -> {
                val path = call.argument<String>("sourcePath").orEmpty()
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "")
                val folder = call.argument<String>("folder")?.let { sanitize(it, "").trim('.') }
                val tree = call.argument<String>("directoryUri")?.takeIf { it.isNotBlank() }
                val expected = call.argument<Number>("size")?.toLong() ?: 0L
                io.execute {
                    try {
                        val source = File(path).canonicalFile
                        val ext = fileName.substringAfterLast('.', "").lowercase()
                        val mime = when (ext) {
                            "mp4" -> "video/mp4"
                            "m4a" -> "audio/mp4"
                            "mp3" -> "audio/mpeg"
                            "wav", "aac", "ogg", "flac" -> "audio/$ext"
                            "cbz" -> "application/vnd.comicbook+zip"
                            "zip" -> "application/zip"
                            "png", "jpg", "gif", "webp", "avif", "heic" -> imageMimeTypeFor(fileName)
                            else -> throw IOException("不支持的文件类型")
                        }
                        val allowed = when {
                            ext == "cbz" || ext == "zip" ->
                                source.parentFile?.parentFile == ctx.cacheDir.canonicalFile &&
                                    source.parentFile?.name?.startsWith("comic-export-") == true
                            mime.startsWith("image/") ->
                                source.startsWith(File(ctx.filesDir, "offline-comics").canonicalFile) &&
                                    source.extension == "img"
                            else -> {
                                val dir = if (ext == "mp4") "offline-video" else "offline-audio"
                                source.parentFile == File(ctx.filesDir, dir).canonicalFile &&
                                    source.extension in listOf("mp4", "m4a")
                            }
                        }
                        if (!allowed || !source.isFile || expected <= 0 || source.length() != expected ||
                            folder?.isBlank() == true) throw IOException("缓存无效")
                        val copy: (OutputStream) -> Unit = { output ->
                            source.inputStream().use { input ->
                                if (input.copyTo(output, 128 * 1024) != expected) throw IOException("缓存文件已变更")
                            }
                        }
                        val saved = if (tree == null) {
                            save(ctx, fileName, mime, folder, copy)
                        } else {
                            saveToSafTree(ctx, Uri.parse(tree), fileName, mime, folder, copy)
                        }
                        main.post { result.success(saved) }
                    } catch (error: Exception) {
                        main.post { result.error("write_failed", "无法保存媒体，请检查缓存、空间和目录权限", null) }
                    }
                }
            }
            "saveText" -> {
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "book.txt")
                val bytes = call.argument<ByteArray>("bytes")
                    ?: call.argument<String>("text").orEmpty().toByteArray(Charsets.UTF_8)
                val directoryUri = call.argument<String>("directoryUri")?.trim()?.takeIf { it.isNotEmpty() }
                io.execute {
                    var errorCode = "write_failed"
                    var errorMessage = "无法写入系统下载目录"
                    val answer = try {
                        if (directoryUri != null) {
                            saveToSafTree(ctx, Uri.parse(directoryUri), fileName, mimeTypeFor(fileName)) { it.write(bytes) }
                        } else {
                            save(ctx, fileName, mimeTypeFor(fileName)) { it.write(bytes) }
                        }
                    } catch (error: DirectoryUnavailableException) {
                        errorCode = "directory_unavailable"
                        errorMessage = error.message ?: "自定义导出目录权限已失效，请重新选择目录"
                        null
                    } catch (error: Exception) {
                        Log.w("DownloadsPlugin", "saveText failed: ${error.javaClass.simpleName}: ${error.message}", error)
                        if (directoryUri != null) {
                            errorMessage = "无法写入所选导出目录"
                        }
                        null
                    }
                    main.post {
                        if (answer == null) {
                            result.error(errorCode, errorMessage, null)
                        } else {
                            result.success(answer)
                        }
                    }
                }
            }
            "saveBytes" -> {
                val fileName = sanitize(call.argument<String>("fileName").orEmpty(), "book.epub")
                val arguments = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val directoryUri = call.argument<String>("directoryUri")?.trim()?.takeIf { it.isNotEmpty() }
                io.execute {
                    var errorCode = "write_failed"
                    var errorMessage = "无法写入系统下载目录"
                    val answer = try {
                        withEpubExport(ctx.cacheDir, fileName, arguments) { write ->
                            if (directoryUri != null) {
                                saveToSafTree(ctx, Uri.parse(directoryUri), fileName, "application/epub+zip", write = write)
                            } else {
                                save(ctx, fileName, "application/epub+zip", write = write)
                            }
                        } ?: run {
                            errorCode = "invalid_argument"
                            errorMessage = "EPUB 文件名或内容无效"
                            null
                        }
                    } catch (error: DirectoryUnavailableException) {
                        errorCode = "directory_unavailable"
                        errorMessage = error.message ?: "自定义导出目录权限已失效，请重新选择目录"
                        null
                    } catch (error: Exception) {
                        Log.w("DownloadsPlugin", "saveBytes failed: ${error.javaClass.simpleName}: ${error.message}", error)
                        if (directoryUri != null) {
                            errorMessage = "无法写入所选导出目录"
                        }
                        null
                    }
                    main.post {
                        if (answer == null) {
                            result.error(errorCode, errorMessage, null)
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

    private fun save(
        ctx: Context,
        fileName: String,
        mimeType: String,
        folder: String? = null,
        write: (OutputStream) -> Unit,
    ): Map<String, Any> {
        val relative = Environment.DIRECTORY_DOWNLOADS + (folder?.let { "/$it" } ?: "")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = ctx.contentResolver
            val pending = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relative)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri: Uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, pending)
                ?: throw IOException("MediaStore 拒绝了导出条目")
            try {
                val out = resolver.openOutputStream(uri, "w")
                    ?: throw IOException("无法打开导出目标")
                out.use {
                    write(it)
                    it.flush()
                }
                val published = resolver.update(
                    uri,
                    ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                    null,
                    null,
                )
                if (published == 0) throw IOException("无法发布下载文件")
            } catch (error: Exception) {
                // A half-written pending row would show up as a broken file.
                runCatching { resolver.delete(uri, null, null) }
                throw error
            }
            // A display name lookup can fail after the download is already visible.
            val stored = queryOpenableDisplayName(resolver, uri) ?: fileName
            val downloads = Environment.getExternalStoragePublicDirectory(
                relative,
            )
            return mapOf(
                "path" to "${downloads.absolutePath}/$stored",
                "uri" to uri.toString(),
                "public" to true,
            )
        }

        val base = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: ctx.filesDir
        val directory = if (folder == null) base else File(base, folder)
        directory.mkdirs()
        val file = uniqueFile(directory, fileName)
        try {
            file.outputStream().use(write)
        } catch (error: Exception) {
            file.delete()
            throw error
        }
        return mapOf("path" to file.absolutePath, "public" to false)
    }

    private fun pickExportDirectory(ctx: Context, result: MethodChannel.Result) {
        if (pendingDirectoryResult != null) {
            result.error("picker_busy", "目录选择器正在打开", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("no_activity", "当前窗口尚未就绪", null)
            return
        }
        val grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
            Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(grantFlags)
        }
        pendingDirectoryResult = result
        try {
            pendingPickerToken = DocumentPickerBridge.launch(
                activity = activity,
                intents = listOf(intent),
                chooserTitle = "选择导出文件夹",
                grantFlags = grantFlags,
                persistable = true,
            ) { outcome ->
                pendingPickerToken = null
                val pending = pendingDirectoryResult
                pendingDirectoryResult = null
                try {
                    if (outcome.resultCode == DocumentPickerBridge.RESULT_LAUNCH_FAILED) {
                        pending?.error("picker_unavailable", "系统不支持文件夹选择器", null)
                        return@launch
                    }
                    if (outcome.resultCode != Activity.RESULT_OK) {
                        pending?.success(null)
                        return@launch
                    }
                    val treeUri = outcome.data?.data
                    if (treeUri == null) {
                        pending?.success(null)
                        return@launch
                    }
                    val hasWriteGrant = runCatching {
                        ctx.contentResolver.persistedUriPermissions.any {
                            it.uri == treeUri && it.isWritePermission
                        }
                    }.getOrDefault(false)
                    if (!hasWriteGrant) {
                        pending?.error(
                            "directory_unwritable",
                            "所选目录不支持持久化写入，请选择本地存储文件夹",
                            null,
                        )
                        return@launch
                    }
                    val displayPath = formatTreeDisplayPath(ctx, treeUri)
                    pending?.success(
                        mapOf(
                            "uri" to treeUri.toString(),
                            "displayPath" to displayPath,
                        ),
                    )
                } finally {
                    outcome.release()
                }
            }
        } catch (error: Throwable) {
            pendingDirectoryResult = null
            pendingPickerToken = null
            result.error("picker_failed", "无法打开系统文件夹选择器", error.message)
        }
    }

    private fun saveToSafTree(
        ctx: Context,
        treeUri: Uri,
        fileName: String,
        mimeType: String,
        folder: String? = null,
        write: (OutputStream) -> Unit,
    ): Map<String, Any> {
        val resolver = ctx.contentResolver
        val hasGrant = runCatching {
            resolver.persistedUriPermissions.any { it.uri == treeUri && it.isWritePermission }
        }.getOrDefault(false)
        if (!hasGrant) {
            throw DirectoryUnavailableException("自定义导出目录权限已失效，请重新选择目录或恢复默认下载目录")
        }
        val treeDocId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (_: Exception) {
            throw DirectoryUnavailableException("自定义导出目录无效，请重新选择目录")
        }
        val root = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
        val parentDocUri = if (folder == null) root else {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, treeDocId)
            val columns = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            )
            val directoryMime = DocumentsContract.Document.MIME_TYPE_DIR
            val found = resolver.query(children, columns, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (cursor.getString(1) == folder && cursor.getString(2) == directoryMime) {
                        return@use DocumentsContract.buildDocumentUriUsingTree(treeUri, cursor.getString(0))
                    }
                }
                null
            }
            found ?: DocumentsContract.createDocument(resolver, root, directoryMime, folder)
                ?: throw IOException("无法创建图片文件夹")
        }
        val createdUri = try {
            DocumentsContract.createDocument(resolver, parentDocUri, mimeType, fileName)
        } catch (_: SecurityException) {
            throw DirectoryUnavailableException("自定义导出目录无写入权限，请重新选择目录")
        } catch (_: FileNotFoundException) {
            throw DirectoryUnavailableException("所选导出目录已被删除或不可访问，请重新选择目录")
        } catch (_: IllegalArgumentException) {
            throw DirectoryUnavailableException("所选导出目录无效或不可写，请重新选择目录")
        } catch (_: UnsupportedOperationException) {
            throw DirectoryUnavailableException("所选导出目录不支持创建文件，请重新选择目录")
        } ?: throw DirectoryUnavailableException("所选导出目录不可写或已被删除，请重新选择目录")

        try {
            val out = resolver.openOutputStream(createdUri, "w")
                ?: throw IOException("无法打开导出文件输出流")
            out.use {
                write(it)
                it.flush()
            }
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, createdUri) }
            throw error
        }

        val stored = queryOpenableDisplayName(resolver, createdUri) ?: fileName
        val dirDisplay = formatTreeDisplayPath(ctx, treeUri).trimEnd('/') + (folder?.let { "/$it" } ?: "")
        return mapOf(
            "path" to "$dirDisplay/$stored",
            "uri" to createdUri.toString(),
            "public" to true,
        )
    }

    private fun formatTreeDisplayPath(ctx: Context, treeUri: Uri): String {
        val docId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
        if (treeUri.authority == "com.android.externalstorage.documents" && docId != null) {
            val sep = docId.indexOf(':')
            if (sep > 0) {
                val volume = docId.substring(0, sep)
                val relative = docId.substring(sep + 1).trim('/')
                val root = when {
                    volume.equals("primary", ignoreCase = true) ->
                        Environment.getExternalStorageDirectory().absolutePath.trimEnd('/')
                    volume.equals("home", ignoreCase = true) ->
                        Environment.getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOCUMENTS,
                        ).absolutePath.trimEnd('/')
                    else -> "/storage/$volume"
                }
                return if (relative.isEmpty()) root else "$root/$relative"
            }
        }
        if (docId != null) {
            val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
            val name = queryOpenableDisplayName(ctx.contentResolver, docUri)
            if (!name.isNullOrBlank()) {
                return name
            }
        }
        return treeUri.lastPathSegment ?: treeUri.toString()
    }

    private fun queryOpenableDisplayName(resolver: ContentResolver, uri: Uri): String? =
        runCatching {
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        }.getOrNull()

    private fun openFile(ctx: Context, call: MethodCall, result: MethodChannel.Result) {
        val rawUri = call.argument<String>("uri")?.trim().orEmpty()
        val mimeType = call.argument<String>("mimeType")?.trim().orEmpty().ifEmpty { "*/*" }
        if (rawUri.isEmpty() || !rawUri.startsWith("content://")) {
            result.error("no_uri", "当前导出位置不支持通过系统应用直接打开", null)
            return
        }
        val uri = Uri.parse(rawUri)
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val activity = activityBinding?.activity
        try {
            if (activity != null) {
                activity.startActivity(viewIntent)
            } else {
                viewIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ctx.startActivity(viewIntent)
            }
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.error("no_app", "系统未安装可打开此类型文件的应用", null)
        } catch (error: Exception) {
            result.error("open_failed", "无法打开导出文件：${error.message ?: error.javaClass.simpleName}", null)
        }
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
