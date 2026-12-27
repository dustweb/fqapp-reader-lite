package com.fqapp.fqapp

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * SAF picker for local novels (TXT / EPUB).
 * Supports single pick (`pickBookFile`), multi-file batch pick (`pickBookFiles`),
 * folder scan (`pickBookFolder`), and streaming single-token read (`readPickedBook`)
 * so large batches never exceed Android Binder limits or OOM.
 */
class LocalBookPickerPlugin : FlutterPlugin, ActivityAware,
    MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener {
    private enum class PickKind { SINGLE, MULTIPLE, FOLDER }

    private data class Pending(
        val result: MethodChannel.Result,
        val requestCode: Int,
        val kind: PickKind,
        var token: Int? = null,
    )

    private data class AuthorizedEntry(
        val uri: Uri,
        val name: String,
        val grant: Uri = uri,
    )

    private lateinit var appContext: android.content.Context
    private lateinit var channel: MethodChannel
    private var activityBinding: ActivityPluginBinding? = null
    private var pending: Pending? = null
    private val nextRequestCode = AtomicInteger(REQUEST_CODE_BASE)
    private val authorizedTokens = ConcurrentHashMap<String, AuthorizedEntry>()
    private var persistedBatchUris = emptySet<Uri>()
    private val limitedBatchUris = mutableSetOf<Uri>()
    private val grants by lazy { LocalBookGrants.get(appContext) }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val sourceReads = BookSourceReads(mainHandler)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        ioExecutor.execute { LocalBookGrants.get(appContext) }
        channel = MethodChannel(binding.binaryMessenger, "fqapp/local_books")
        channel.setMethodCallHandler(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        // Keep pending picker alive across activity rotation/config changes.
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    override fun onDetachedFromActivity() {
        cancelPending("应用窗口已关闭")
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cancelPending("应用已关闭")
        ioExecutor.execute(::releaseBatch)
        channel.setMethodCallHandler(null)
        ioExecutor.shutdown()
        sourceReads.close()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickBookFile" -> launchPicker(PickKind.SINGLE, result)
            "pickBookFiles" -> launchPicker(PickKind.MULTIPLE, result)
            "pickBookFolder" -> launchPicker(PickKind.FOLDER, result)
            "readPickedBook" -> readPickedBook(call, result)
            "readBookSource" -> {
                val token = call.argument<String>("token").orEmpty()
                val hash = call.argument<String>("sha256")
                sourceReads.read(token, hash, { readBookSource(token, it) }) { value ->
                    value.fold(
                        onSuccess = { result.success(it) },
                        onFailure = { result.error("BOOK_SOURCE_FAILED", "无法访问原文件", null) },
                    )
                }
            }
            "retainPickedBook", "confirmPickedBook", "releaseBookSource", "releasePickedBooks" -> {
                val token = call.argument<String>("token").orEmpty()
                if (call.method == "releaseBookSource") sourceReads.forget(token)
                ioExecutor.execute {
                    val value = runCatching {
                        when (call.method) {
                            "retainPickedBook" -> retainPickedBook(
                                token,
                                call.argument<String>("bookId").orEmpty(),
                                call.argument<String>("previousToken"),
                            )
                            "confirmPickedBook" -> grants.confirm(token)
                            "releaseBookSource" -> grants.release(token)
                            else -> {
                                releaseBatch()
                                null
                            }
                        }
                    }
                    mainHandler.post {
                        value.fold(
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("BOOK_SOURCE_FAILED", "无法访问原文件", null) },
                        )
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun launchPicker(kind: PickKind, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("PICKER_BUSY", "文件选择器正在使用", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "文件选择器尚未就绪", null)
            return
        }
        val code = nextRequestCode.getAndIncrement()
        val intents = DocumentPickerBridge.buildBookPickerIntents(
            multiple = kind == PickKind.MULTIPLE,
            folder = kind == PickKind.FOLDER,
        )
        val current = Pending(result, code, kind)
        pending = current
        try {
            current.token = DocumentPickerBridge.launch(
                activity = activity,
                intents = intents,
                grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION,
                // Take the persistent grant on our I/O thread after recording
                // ownership and before the proxy finishes via Outcome.release().
                persistable = false,
            ) { outcome ->
                handleOutcome(current, outcome)
            }
        } catch (error: Exception) {
            pending = null
            result.error("PICKER_UNAVAILABLE", error.message ?: "无法打开文件选择器", null)
        }
    }

    private fun readPickedBook(call: MethodCall, result: MethodChannel.Result) {
        val token = call.argument<String>("token")?.trim().orEmpty()
        val entry = authorizedTokens[token]
        if (token.isEmpty() || entry == null) {
            result.error("INVALID_TOKEN", "文件授权已过期，请重新选择", null)
            return
        }
        ioExecutor.execute {
            val loaded = runCatching { readForImport(token, entry) }
            mainHandler.post {
                loaded.fold(
                    onSuccess = { result.success(it) },
                    onFailure = {
                        result.error("BOOK_IMPORT_READ_FAILED", it.message ?: "读取书籍文件失败", null)
                    },
                )
            }
        }
    }

    private fun readForImport(token: String, entry: AuthorizedEntry): Map<String, Any?> {
        val payload = readDocument(entry.uri, entry.name)
        // GET_CONTENT and some providers only grant access for this import.
        return when (entry.grant) {
            in persistedBatchUris -> payload + ("sourceToken" to token)
            in limitedBatchUris -> payload + ("sourceGrantLimit" to true)
            else -> payload
        }
    }

    // Only picker-issued tokens can be retained. No URI or path is accepted
    // from Flutter, including when opening a book restored from disk.
    private fun retainPickedBook(token: String, bookId: String, previousToken: String?): Boolean {
        val entry = authorizedTokens[token] ?: return false
        if (entry.grant !in persistedBatchUris) return false
        return grants.retain(token, entry.uri, entry.grant, bookId, previousToken)
    }

    private fun readBookSource(token: String, read: BookSourceReads.Read): Map<String, Any?>? {
        val uri = Uri.parse(grants.document(token) ?: return null)
        return read.fromProvider(uri.authority ?: return null) {
            // A typo fix may preserve size and the provider may omit dates.
            val digest = MessageDigest.getInstance("SHA-256")
            val length = readChunks(uri, read) { buffer, count -> digest.update(buffer, 0, count) }
            read.verifiedPayload(digest.digest()) {
                readDocument(uri, expectedLength = length, read = read)
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        val current = pending ?: return false
        if (requestCode != current.requestCode) return false
        handleOutcome(current, DocumentPickerBridge.Outcome(resultCode, data))
        return true
    }

    private fun handleOutcome(current: Pending, outcome: DocumentPickerBridge.Outcome) {
        if (pending !== current) {
            outcome.release()
            return
        }
        current.token = null
        if (outcome.resultCode == DocumentPickerBridge.RESULT_LAUNCH_FAILED) {
            pending = null
            outcome.release()
            current.result.error("PICKER_UNAVAILABLE", "无法打开文件选择器", null)
            return
        }
        val data = outcome.data
        if (outcome.resultCode != Activity.RESULT_OK || data == null) {
            pending = null
            outcome.release()
            current.result.success(null)
            return
        }
        val uris = if (current.kind == PickKind.MULTIPLE) {
            DocumentPickerBridge.extractMultipleUris(data).take(MAX_BATCH_FILES)
        } else {
            listOfNotNull(DocumentPickerBridge.extractSingleUri(data))
        }
        if (uris.isEmpty()) {
            pending = null
            outcome.release()
            current.result.success(null)
            return
        }
        ioExecutor.execute {
            val loaded = try {
                runCatching {
                    releaseBatch()
                    persistedBatchUris = grants.beginBatch(uris) { limitedBatchUris.add(it) }
                    when (current.kind) {
                        PickKind.SINGLE -> {
                            val token = UUID.randomUUID().toString()
                            val entry = AuthorizedEntry(uris.first(), "book")
                            authorizedTokens[token] = entry
                            readForImport(token, entry)
                        }
                        PickKind.MULTIPLE -> registerBatchUris(uris)
                        PickKind.FOLDER -> scanFolderTree(uris.first())
                    }
                }.onFailure { releaseBatch() }
            } finally {
                outcome.release()
            }
            mainHandler.post {
                if (pending !== current) return@post
                pending = null
                loaded.fold(
                    onSuccess = { current.result.success(it) },
                    onFailure = {
                        if (current.kind == PickKind.FOLDER) {
                            current.result.error("BOOK_FOLDER_SCAN_FAILED", it.message ?: "扫描文件夹失败", null)
                        } else {
                            current.result.error("BOOK_IMPORT_READ_FAILED", it.message ?: "读取书籍文件失败", null)
                        }
                    },
                )
            }
        }
    }

    private fun releaseBatch() {
        authorizedTokens.clear()
        grants.endBatch(persistedBatchUris)
        persistedBatchUris = emptySet()
        limitedBatchUris.clear()
    }

    private fun registerBatchUris(uris: List<Uri>): List<Map<String, Any?>> {
        val resolver = appContext.contentResolver
        val items = ArrayList<Map<String, Any?>>(uris.size)
        for (uri in uris) {
            var name = "book"
            var size = -1L
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    cursor.getString(0)?.take(240)?.let { if (it.isNotEmpty()) name = it }
                    if (!cursor.isNull(1)) size = cursor.getLong(1)
                }
            }
            val token = UUID.randomUUID().toString()
            authorizedTokens[token] = AuthorizedEntry(uri, name)
            items.add(
                mapOf(
                    "token" to token,
                    "name" to name,
                    "relativePath" to name,
                    "size" to size,
                ),
            )
        }
        return items
    }

    private fun scanFolderTree(treeUri: Uri): Map<String, Any?> {
        val resolver = appContext.contentResolver
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        val rootDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
        val folderName = resolver.query(
            rootDocUri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0)?.take(120) else null
        } ?: "所选文件夹"

        data class DirTask(val docId: String, val prefix: String, val depth: Int)

        val queue = ArrayDeque<DirTask>()
        val visited = HashSet<String>()
        queue.add(DirTask(rootDocId, "", 0))
        visited.add(rootDocId)

        val files = ArrayList<Map<String, Any?>>()
        var truncated = false
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )

        while (queue.isNotEmpty() && !truncated) {
            val task = queue.removeFirst()
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, task.docId)
            resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    val docId = cursor.getString(0) ?: continue
                    val name = cursor.getString(1)?.take(240) ?: continue
                    if (name.startsWith(".")) continue
                    val mime = cursor.getString(2) ?: ""
                    val size = if (cursor.isNull(3)) -1L else cursor.getLong(3)
                    val relPath = if (task.prefix.isEmpty()) name else "${task.prefix}/$name"

                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (task.depth < MAX_FOLDER_DEPTH && visited.add(docId)) {
                            queue.addLast(DirTask(docId, relPath, task.depth + 1))
                        }
                        continue
                    }

                    val lower = name.lowercase()
                    if (!lower.endsWith(".txt") && !lower.endsWith(".epub") && !lower.endsWith(".pdf") && !lower.endsWith(".mobi") && !lower.endsWith(".azw3")) continue
                    if (files.size >= MAX_BATCH_FILES) {
                        truncated = true
                        break
                    }
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    val token = UUID.randomUUID().toString()
                    authorizedTokens[token] = AuthorizedEntry(docUri, name, treeUri)
                    files.add(
                        mapOf(
                            "token" to token,
                            "name" to name,
                            "relativePath" to relPath,
                            "size" to size,
                        ),
                    )
                }
            }
        }
        files.sortBy { (it["relativePath"] as? String)?.lowercase() ?: "" }
        return mapOf(
            "folderName" to folderName,
            "truncated" to truncated,
            "files" to files,
        )
    }

    private fun readDocument(
        uri: Uri,
        fallbackName: String = "book",
        expectedLength: Int? = null,
        read: BookSourceReads.Read? = null,
    ): Map<String, Any?> {
        val resolver = appContext.contentResolver
        val name = resolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null, read?.signal,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0)?.take(240) else null
        } ?: fallbackName
        val bytes = if (expectedLength != null) {
            // The hash pass already counted bytes. Avoid a second full-size
            // ByteArrayOutputStream copy when several sources are open.
            val data = ByteArray(expectedLength)
            var offset = 0
            readChunks(uri, read) { buffer, count ->
                check(offset + count <= data.size)
                buffer.copyInto(data, offset, 0, count)
                offset += count
            }
            check(offset == data.size)
            data
        } else {
            val output = ByteArrayOutputStream()
            readChunks(uri) { buffer, count -> output.write(buffer, 0, count) }
            output.toByteArray()
        }
        // Dart owns strict BOM/UTF-8 detection and the legacy encoding picker.
        return mapOf("name" to name, "byteLength" to bytes.size, "bytes" to bytes)
    }

    private fun readChunks(
        uri: Uri,
        read: BookSourceReads.Read? = null,
        consume: (ByteArray, Int) -> Unit,
    ): Int {
        fun chunks(input: InputStream): Int {
            val buffer = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                read?.signal?.throwIfCanceled()
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                require(total <= MAX_FILE_BYTES) { "请选择小于 32 MB 的 TXT、EPUB、PDF、MOBI 或 AZW3 文件" }
                consume(buffer, count)
            }
            return total
        }
        val resolver = appContext.contentResolver
        if (read == null) return resolver.openInputStream(uri)?.use(::chunks) ?: error("无法读取所选文件")
        return resolver.openAssetFileDescriptor(uri, "r", read.signal)?.use { descriptor ->
            descriptor.createInputStream().use { read.reading(it, ::chunks) }
        } ?: error("无法读取所选文件")
    }

    private fun cancelPending(message: String) {
        val current = pending ?: return
        DocumentPickerBridge.cancel(current.token)
        ioExecutor.execute(::releaseBatch)
        pending = null
        current.result.error("PICKER_CANCELED", message, null)
    }

    companion object {
        private const val REQUEST_CODE_BASE = 53271
        private const val MAX_FILE_BYTES = 32 * 1024 * 1024
        private const val MAX_BATCH_FILES = 500
        private const val MAX_FOLDER_DEPTH = 10
    }
}
