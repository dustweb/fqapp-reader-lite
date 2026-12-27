package com.fqapp.fqapp

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.Rect
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.ActionMode
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.net.URLConnection
import java.util.ArrayDeque
import java.util.UUID

class ReaderEpubPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        binding.platformViewRegistry.registerViewFactory(
            "fqapp/reader_epub", ReaderEpubFactory(binding.applicationContext, binding.binaryMessenger),
        )
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = Unit
}

internal fun readerEpubHasContinuation(
    direction: Int, hasWindow: Boolean, hasPrevious: Boolean, hasNext: Boolean,
    section: Int, sectionCount: Int,
): Boolean {
    if (direction == 0) return false
    if (hasWindow) return if (direction < 0) hasPrevious else hasNext
    return if (direction < 0) section > 0 else section < sectionCount - 1
}

/** A chapter switch may skip a placeholder or run in reverse order. Only the
 * exact neighbour selected by the reader can inherit queued relative turns. */
internal class ReaderEpubBoundary(val source: String, val target: String?) {
    fun accepts(key: String) = target == null || target == key

    fun carry(command: JSONObject, key: String, revision: Any): Boolean {
        if (target != key || command.optString("docKey") != source) return false
        val name = command.optString("name")
        if (name != "next" && name != "previous") return false
        command.put("docKey", key)
        command.put("contentRevision", revision)
        command.remove("section")
        return true
    }
}

// The WebView and its requestAnimationFrame callbacks can be suspended while
// the app is hidden. Never turn a background pause into a permanent load error.
internal fun readerEpubTimeout(handler: Handler, web: View, delay: Long, action: () -> Unit): Runnable =
    object : Runnable {
        override fun run() {
            if (web.windowVisibility != View.VISIBLE || !web.isShown) handler.postDelayed(this, delay)
            else action()
        }
    }.also { handler.postDelayed(it, delay) }

private class ReaderEpubFactory(private val context: Context, private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        ReaderEpubView(context, messenger, viewId, args as? Map<*, *> ?: emptyMap<Any, Any>())
}

/** Keep Chromium's native selection handles, with its actions owned by Flutter. */
private class ReaderEpubWebView(context: Context) : WebView(context) {
    private fun withoutMenu(callback: ActionMode.Callback) = object : ActionMode.Callback2() {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
            val accepted = callback.onCreateActionMode(mode, menu)
            menu.clear()
            return accepted
        }
        override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean {
            callback.onPrepareActionMode(mode, menu)
            menu.clear()
            return false
        }
        override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = false
        override fun onDestroyActionMode(mode: ActionMode) = callback.onDestroyActionMode(mode)
        override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) {
            if (callback is ActionMode.Callback2) callback.onGetContentRect(mode, view, outRect)
            else super.onGetContentRect(mode, view, outRect)
        }
    }
    override fun startActionMode(callback: ActionMode.Callback): ActionMode? =
        super.startActionMode(withoutMenu(callback))
    override fun startActionMode(callback: ActionMode.Callback, type: Int): ActionMode? =
        super.startActionMode(withoutMenu(callback), type)
}

@SuppressLint("SetJavaScriptEnabled")
private class ReaderEpubView(
    private val context: Context, messenger: BinaryMessenger, id: Int, arguments: Map<*, *>,
) : PlatformView {
    private data class Prepared(
        val epoch: Long, val section: Int, val key: String, val revision: Any,
        val html: String, val projection: JSONObject, val offset: Int,
        val chapterId: String = "", val decorations: JSONArray = JSONArray(),
        val hasPrevious: Boolean? = null, val hasNext: Boolean? = null,
        val previousDocKey: String? = null, val nextDocKey: String? = null,
    )
    private data class PreparedWindow(
        val epoch: Long, val documents: List<Prepared>, val activeKey: String,
        val anchor: JSONObject, val hasPrevious: Boolean, val hasNext: Boolean,
        val nonce: String,
    )
    private data class Movement(val value: JSONObject, val result: MethodChannel.Result?)
    private val host = "reader.fqapp.invalid"
    private val handler = Handler(Looper.getMainLooper())
    private val snapshots = ReaderEpubSnapshots()
    private val releaseSnapshots = Runnable { snapshots.clear() }
    private val frame = ReaderEpubFrame(context)
    private val turn get() = frame.turn
    private val channel = MethodChannel(messenger, "fqapp/reader_epub/$id")
    private val web = ReaderEpubWebView(context)
    private val appRoot = File(context.applicationInfo.dataDir).canonicalFile
    private val root = File(arguments["directory"]?.toString() ?: "").canonicalFile
    @Volatile private var allowedPrivateAssets = readPrivateAssets(arguments["privateAssets"])
    private val sections = (arguments["sections"] as? List<*>)?.mapNotNull { (it as? Map<*, *>)?.get("path") as? String } ?: emptyList()
    private var section = (arguments["section"] as? Number)?.toInt()?.coerceIn(0, (sections.size - 1).coerceAtLeast(0)) ?: 0
    private var options = JSONObject(arguments["options"] as? Map<*, *> ?: emptyMap<Any, Any>())
    @Volatile private var prepared: Prepared? = null
    @Volatile private var preparedWindow: PreparedWindow? = null
    private var epoch = 0L
    private var bootedEpoch = -1L
    private var sequence = 0L
    private var layoutRevision = 0
    private var ready = false
    private var disposed = false
    private var prepareResult: MethodChannel.Result? = null
    private var movement: Movement? = null
    private val movements = ArrayDeque<Movement>()
    private var boundary: ReaderEpubBoundary? = null
    private var presentationTimeout: Runnable? = null
    private val latestDecorations = mutableMapOf<String, JSONObject>()
    private var lastPosition: JSONObject? = null
    private var movementTimeout: Runnable? = null
    private var prepareTimeout: Runnable? = null
    private var boundaryTimeout: Runnable? = null
    private val runtime = context.assets.open("reader_epub.js").bufferedReader().use { it.readText() }

    init {
        require(root.path.startsWith(appRoot.path + File.separator)) { "EPUB目录必须位于应用私有目录" }
        web.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            databaseEnabled = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            builtInZoomControls = false
            displayZoomControls = false
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW
            textZoom = 100
        }
        web.setBackgroundColor(Color.TRANSPARENT)
        updateRenderingMode()
        web.isVerticalScrollBarEnabled = false
        web.isHorizontalScrollBarEnabled = false
        web.addJavascriptInterface(object {
            @JavascriptInterface fun event(message: String) {
                handler.post {
                    if (!disposed) try { receive(JSONObject(message)) }
                    catch (error: Exception) { nativeError("INVALID_EVENT", error.message ?: "EPUB 事件无效") }
                }
            }
        }, "FqReader")
        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse = resource(request.url, request.isForMainFrame)
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (isPreparedNavigation(request.url)) return false
                if (request.isForMainFrame) emit(JSONObject().put("type", "link").put("url", request.url.toString()).put("sourceOffset", JSONObject.NULL))
                return true
            }
            override fun onPageFinished(view: WebView, url: String) {
                val current = prepared ?: return
                if (disposed || Uri.parse(url).getQueryParameter("__fq_load") != current.epoch.toString() || bootedEpoch == current.epoch) return
                bootedEpoch = current.epoch
                val window = preparedWindow
                if (window != null) view.evaluateJavascript("$runtime\n;window.__fqEpub.bootWindow(${windowValue(window)});", null)
                else {
                    val value = JSONObject().put("docKey", current.key).put("contentRevision", current.revision)
                        .put("section", current.section).put("offset", current.offset).put("options", options).put("projection", current.projection)
                    view.evaluateJavascript("$runtime\n;window.__fqEpub.boot($value);", null)
                }
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: android.webkit.WebResourceError) {
                if (request.isForMainFrame && request.url.getQueryParameter("__fq_load") == prepared?.epoch.toString()) failPending("LOAD_FAILED", error.description.toString())
            }
            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                failPending("RENDERER_GONE", "EPUB 渲染进程已退出，请重新打开阅读页")
                return true
            }
        }
        frame.addView(web, FrameLayout.LayoutParams(-1, -1))
        channel.setMethodCallHandler { call, result ->
            if (disposed) { result.error("CLOSED", "EPUB 已关闭", null); return@setMethodCallHandler }
            when (call.method) {
                "apply" -> {
                    val updated = JSONObject(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                    if (updated.toString() != options.toString()) {
                        options = updated
                        updateRenderingMode()
                        if (bootedEpoch == prepared?.epoch) { ready = false; web.evaluateJavascript("window.__fqEpub.apply($options);", null) }
                    }
                    result.success(null)
                }
                "command" -> {
                    val value = JSONObject(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                    when (value.optString("name")) {
                        "prepare" -> prepare(value, result)
                        "prepareWindow" -> prepareWindow(value, result)
                        else -> command(value, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun matches(value: JSONObject): Boolean {
        return documentFor(value) != null
    }

    private fun documentFor(value: JSONObject): Prepared? =
        (preparedWindow?.documents ?: listOfNotNull(prepared)).find {
            value.optString("docKey") == it.key && value.opt("contentRevision").toString() == it.revision.toString()
        }

    private fun decorationKey(document: Prepared) = "${document.key}\u0000${document.revision}"

    private fun readPrivateAssets(value: Any?): Set<String> {
        if (value == null || value === JSONObject.NULL) return emptySet()
        val paths = when (value) {
            is JSONArray -> (0 until value.length()).map { value.get(it) }
            is List<*> -> value
            else -> throw IllegalArgumentException("privateAssets 必须是绝对路径列表")
        }
        return paths.map { item ->
            val path = item as? String ?: throw IllegalArgumentException("privateAssets 路径必须是字符串")
            val file = File(path)
            require(file.isAbsolute) { "privateAssets 路径必须是绝对路径" }
            val canonical = file.canonicalFile
            require(canonical.path.startsWith(appRoot.path + File.separator)) { "privateAssets 必须位于应用私有目录" }
            canonical.path
        }.toSet()
    }

    private fun projection(value: JSONObject): JSONObject? {
        val raw = value.optJSONObject("projection") ?: return null
        val result = JSONObject(raw.toString())
        if (value.has("sourceLength")) result.put("sourceLength", value.getInt("sourceLength"))
        return result
    }

    private fun prepare(value: JSONObject, result: MethodChannel.Result) {
        val nextSection = value.optInt("section", section)
        if (nextSection !in sections.indices || value.optString("docKey").isEmpty() || !value.has("html")) {
            result.error("BAD_PREPARATION", "EPUB 章节或投影无效", null); return
        }
        val projection = projection(value) ?: run { result.error("BAD_PROJECTION", "缺少 EPUB 位置投影", null); return }
        val assets = try { readPrivateAssets(value.opt("privateAssets")) } catch (error: Exception) {
            result.error("BAD_PRIVATE_ASSETS", error.message, null); return
        }
        section = nextSection; ready = false; layoutRevision = 0; lastPosition = null
        latestDecorations.clear(); preparedWindow = null; allowedPrivateAssets = assets
        val current = Prepared(++epoch, section, value.getString("docKey"), value.opt("contentRevision") ?: 0,
            withViewport(value.getString("html")), projection, value.optInt("offset", 0),
            hasPrevious = value.opt("hasPrevious") as? Boolean,
            hasNext = value.opt("hasNext") as? Boolean,
            previousDocKey = value.opt("previousDocKey") as? String,
            nextDocKey = value.opt("nextDocKey") as? String)
        cancelPending("SUPERSEDED", "EPUB 正文已更新", keepBoundary = boundary?.accepts(current.key) == true, next = current)
        prepared = current
        prepareResult = result
        prepareTimeout = readerEpubTimeout(handler, web, 30000) {
            if (prepared === current && prepareResult != null) failPending("PREPARE_TIMEOUT", "EPUB 排版超时")
        }
        val path = sections[section].split('/').joinToString("/") { Uri.encode(it) }
        web.loadUrl("https://$host/$path?__fq_load=${current.epoch}")
    }

    private fun prepareWindow(value: JSONObject, result: MethodChannel.Result) {
        val incoming = value.optJSONArray("documents")
        if (incoming == null || incoming.length() == 0) { result.error("BAD_PREPARATION", "连续章节窗口为空", null); return }
        val nextEpoch = epoch + 1
        val documents = mutableListOf<Prepared>()
        for (index in 0 until incoming.length()) {
            val item = incoming.optJSONObject(index)
            val nextSection = item?.optInt("section", -1) ?: -1
            if (item == null || nextSection !in sections.indices || item.optString("docKey").isEmpty() || !item.has("html")) {
                result.error("BAD_PREPARATION", "连续章节窗口内容无效", null); return
            }
            val projected = projection(item) ?: run { result.error("BAD_PROJECTION", "连续章节缺少位置投影", null); return }
            documents.add(Prepared(nextEpoch, nextSection, item.getString("docKey"), item.opt("contentRevision") ?: 0,
                withViewport(item.getString("html")), projected, 0, item.optString("chapterId"), item.optJSONArray("decorations") ?: JSONArray()))
        }
        if (documents.map { it.key }.distinct().size != documents.size) { result.error("BAD_PREPARATION", "连续章节标识重复", null); return }
        val activeKey = value.optString("activeDocKey")
        val active = documents.find { it.key == activeKey } ?: run { result.error("BAD_PREPARATION", "当前章节不在连续窗口中", null); return }
        val anchor = value.optJSONObject("anchor") ?: JSONObject().put("docKey", active.key).put("offset", 0).put("viewportY", 0)
        if (documents.none { it.key == anchor.optString("docKey") }) { result.error("BAD_PREPARATION", "连续章节锚点不在窗口中", null); return }
        val assets = try { readPrivateAssets(value.opt("privateAssets")) } catch (error: Exception) {
            result.error("BAD_PRIVATE_ASSETS", error.message, null); return
        }
        val reuse = preparedWindow != null && bootedEpoch == prepared?.epoch
        if (reuse) {
            prepareTimeout?.let(handler::removeCallbacks); prepareTimeout = null
            prepareResult?.error("SUPERSEDED", "EPUB 连续窗口已更新", null); prepareResult = null
            val pending = movement
            if (pending != null && documents.none { pending.value.optString("docKey") == it.key && pending.value.opt("contentRevision").toString() == it.revision.toString() }) {
                movementTimeout?.let(handler::removeCallbacks); movementTimeout = null
                pending.result?.error("STALE_DOCUMENT", "EPUB 章节已离开连续窗口", null); movement = null
                if (boundary == null) removeTurn()
            }
        } else cancelPending("SUPERSEDED", "EPUB 连续窗口已更新", keepBoundary = boundary?.accepts(active.key) == true)
        epoch = nextEpoch; section = active.section; ready = false; lastPosition = null
        if (!reuse) layoutRevision = 0
        val window = PreparedWindow(epoch, documents.toList(), active.key, JSONObject(anchor.toString()),
            value.optBoolean("hasPrevious"), value.optBoolean("hasNext"), UUID.randomUUID().toString().replace("-", ""))
        preparedWindow = window; prepared = active; allowedPrivateAssets = assets
        latestDecorations.clear()
        for (document in documents) latestDecorations[decorationKey(document)] = JSONObject().put("name", "decorations")
            .put("docKey", document.key).put("contentRevision", document.revision).put("ranges", document.decorations)
        prepareResult = result
        prepareTimeout = readerEpubTimeout(handler, web, 30000) {
            if (preparedWindow === window && prepareResult != null) failPending("PREPARE_TIMEOUT", "EPUB 连续窗口排版超时")
        }
        if (reuse) {
            bootedEpoch = epoch
            web.evaluateJavascript("window.__fqEpub.prepareWindow(${windowValue(window)});", null)
        } else web.loadUrl("https://$host/__reader_window?__fq_load=$epoch")
    }

    private fun documentUrl(document: Prepared): String {
        val path = sections[document.section].split('/').joinToString("/") { Uri.encode(it) }
        return "https://$host/$path?__fq_load=${document.epoch}&__fq_doc=${Uri.encode(document.key)}&__fq_revision=${Uri.encode(document.revision.toString())}"
    }

    private fun windowValue(window: PreparedWindow): JSONObject {
        val documents = JSONArray()
        for (document in window.documents) documents.put(JSONObject().put("chapterId", document.chapterId).put("section", document.section)
            .put("docKey", document.key).put("contentRevision", document.revision).put("sourceLength", document.projection.optInt("sourceLength"))
            .put("decorations", document.decorations).put("url", documentUrl(document)))
        return JSONObject().put("documents", documents).put("activeDocKey", window.activeKey).put("anchor", window.anchor)
            .put("hasPrevious", window.hasPrevious).put("hasNext", window.hasNext).put("options", options)
    }

    private fun isPreparedNavigation(uri: Uri): Boolean {
        if (uri.scheme != "https" || uri.host != host) return false
        val window = preparedWindow
        if (window != null) {
            if (uri.path == "/__reader_window" && uri.getQueryParameter("__fq_load") == window.epoch.toString()) return true
            return window.documents.any { uri.path?.removePrefix("/") == sections[it.section] && uri.getQueryParameter("__fq_doc") == it.key && uri.getQueryParameter("__fq_revision") == it.revision.toString() }
        }
        val current = prepared ?: return false
        return uri.path?.removePrefix("/") == sections[current.section] && uri.getQueryParameter("__fq_load") == current.epoch.toString()
    }

    private fun withViewport(html: String): String {
        val clean = html.replace(Regex("<meta\\b[^>]*(?:name\\s*=\\s*['\"]?viewport['\"]?|http-equiv\\s*=\\s*['\"]?Content-Security-Policy['\"]?)[^>]*>", RegexOption.IGNORE_CASE), "")
        val meta = "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no\">"
        val head = Regex("<head\\b[^>]*>", RegexOption.IGNORE_CASE).find(clean)
        return if (head != null) clean.substring(0, head.range.last + 1) + meta + clean.substring(head.range.last + 1) else meta + clean
    }

    private fun withBootstrap(document: Prepared, nonce: String): String {
        val childOptions = JSONObject(options.toString()).put("embedded", true).put("paged", false)
        val value = JSONObject().put("docKey", document.key).put("contentRevision", document.revision).put("section", document.section)
            .put("offset", 0).put("options", childOptions).put("projection", document.projection)
        val json = value.toString().replace("<", "\\u003c").replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
        val script = "<script nonce=\"$nonce\">${runtime.replace("</", "<\\/")}\n;{const value=$json;value.options.viewportHeight=parent.innerHeight;window.__fqEpub.boot(value);}</script>"
        val end = Regex("</body\\s*>", RegexOption.IGNORE_CASE).find(document.html)
        return if (end == null) document.html + script else document.html.substring(0, end.range.first) + script + document.html.substring(end.range.first)
    }

    private fun command(value: JSONObject, result: MethodChannel.Result?) {
        if (!matches(value)) { result?.error("STALE_DOCUMENT", "EPUB 章节已变化", null); return }
        when (value.optString("name")) {
            "next", "previous", "goTo", "go", "page", "fraction", "scrollAdvance", "refresh" -> {
                if (preparedWindow == null && value.has("section") && value.optInt("section") != section) {
                    result?.error("PREPARE_REQUIRED", "跨章跳转须先准备目标章节投影", null); return
                }
                value.put("requestId", "native-${++sequence}")
                val name = value.optString("name")
                if ((name == "page" || name == "fraction") && !value.optBoolean("animate", true)) {
                    val iter = movements.iterator()
                    while (iter.hasNext()) {
                        val queued = iter.next()
                        val queuedName = queued.value.optString("name")
                        if ((queuedName == "page" || queuedName == "fraction") && !queued.value.optBoolean("animate", true)) {
                            queued.result?.success(null)
                            iter.remove()
                        }
                    }
                }
                movements.add(Movement(value, result))
                turn?.expedite()
                dispatchMovement()
            }
            "decorations" -> {
                documentFor(value)?.let { latestDecorations[decorationKey(it)] = JSONObject(value.toString()).put("follow", false) }
                if (ready) web.evaluateJavascript("window.__fqEpub.command($value);", null)
                result?.success(null)
            }
            "clearSelection" -> {
                if (bootedEpoch == prepared?.epoch) web.evaluateJavascript("window.__fqEpub.command($value);", null)
                result?.success(null)
            }
            "getRect" -> {
                if (!ready) result?.error("NOT_READY", "EPUB 布局尚未就绪", null)
                else web.evaluateJavascript("window.__fqEpub.command($value);") { result?.success(null) }
            }
            else -> { nativeError("UNSUPPORTED_COMMAND", "不支持的 EPUB 命令: ${value.optString("name")}"); result?.error("UNSUPPORTED_COMMAND", value.optString("name"), null) }
        }
    }

    private fun dispatchMovement() {
        if (!ready || disposed || movement != null || boundary != null || turn != null || movements.isEmpty()) return
        val next = movements.removeFirst()
        if (!matches(next.value)) { next.result?.error("STALE_DOCUMENT", "EPUB 章节已变化", null); dispatchMovement(); return }
        val name = next.value.optString("name")
        val animated = name in listOf("next", "previous", "page", "fraction") && next.value.optBoolean("animate", true)
        val requestedAnimation = options.optString("animation", options.optString("pageTurnStyle", "slide"))
        // Ripple belongs to the Flutter page shader. A shared preference must
        // still leave native EPUB pages turnable until that renderer supports it.
        val animation = if (requestedAnimation in setOf("ripple", "ink", "softWipe", "cloud")) "slide" else requestedAnimation
        if (animated && animation !in setOf("curl", "cover", "slide", "scroll", "none")) {
            next.result?.error("UNSUPPORTED_ANIMATION", animation, null)
            nativeError("UNSUPPORTED_ANIMATION", "不支持的翻页动画: $animation"); dispatchMovement(); return
        }
        movement = next
        if (!animated || animation == "none") { sendMovement(next); return }
        val direction = when (name) {
            "previous" -> -1
            "page" -> if (next.value.optInt("index") < (lastPosition?.optInt("pageIndex") ?: 0)) -1 else 1
            "fraction" -> if (next.value.optDouble("fraction") < (lastPosition?.optInt("pageIndex") ?: 0).toDouble() / ((lastPosition?.optInt("pageCount") ?: 1) - 1).coerceAtLeast(1)) -1 else 1
            else -> 1
        }
        val style = if (!options.optBoolean("paged", true)) "scroll" else animation
        handler.removeCallbacks(releaseSnapshots)
        val snapshot = snapshots.capture(web, target = false)
        if (snapshot != null) {
            val color = if (options.optBoolean("transparentBackground")) Color.TRANSPARENT else
                runCatching { Color.parseColor(options.optString("background", "#ffffff")) }.getOrDefault(Color.WHITE)
            frame.turn = ReaderEpubTurnView(context, snapshot, direction, style, color)
        }
        // A snapshot is an enhancement, not a precondition for turning the
        // page: capture failures degrade to an instant, reliable turn.
        sendMovement(next)
    }

    private fun updateRenderingMode() {
        // WebView.draw() only returns the rendered page reliably from a software
        // layer; keep hardware acceleration for instant-turn/scroll-only use.
        val animated = options.optString("animation", "slide") != "none"
        if (!animated) snapshots.clear()
        val layer = if (animated) View.LAYER_TYPE_SOFTWARE else View.LAYER_TYPE_HARDWARE
        if (web.layerType != layer) web.setLayerType(layer, null)
    }

    private fun hasContinuation(direction: Int, current: Prepared): Boolean {
        val window = preparedWindow
        return readerEpubHasContinuation(
            direction, window != null || (current.hasPrevious != null && current.hasNext != null),
            window?.hasPrevious ?: (current.hasPrevious == true), window?.hasNext ?: (current.hasNext == true),
            current.section, sections.size,
        )
    }

    private fun sendMovement(next: Movement) {
        if (disposed || movement !== next) return
        movementTimeout = readerEpubTimeout(handler, web, 12000) {
            if (movement === next) failPending("NAVIGATION_TIMEOUT", "EPUB 翻页未完成")
        }
        web.evaluateJavascript("window.__fqEpub.command(${next.value});", null)
    }

    private fun receive(value: JSONObject) {
        if (!matches(value)) return
        val current = documentFor(value) ?: return
        val incomingRevision = value.optInt("layoutRevision", layoutRevision)
        if (incomingRevision < layoutRevision) return
        layoutRevision = incomingRevision
        when (value.optString("type")) {
            "layout" -> ready = false
            "ready" -> {
                prepared = current; section = current.section
                for (decoration in latestDecorations.values) web.evaluateJavascript("window.__fqEpub.command($decoration);", null)
                val mine = current.epoch
                val revision = layoutRevision
                visualCommit {
                    if (prepared?.epoch != mine || layoutRevision != revision || disposed) return@visualCommit
                    ready = true
                    val result = prepareResult
                    if (result != null && boundary != null) {
                        // From here this overlay belongs to the new document.
                        // A superseding prepare must still be able to cancel the result.
                        boundary = null
                        boundaryTimeout?.let(handler::removeCallbacks); boundaryTimeout = null
                        prepareTimeout?.let(handler::removeCallbacks); prepareTimeout = null
                        animateTarget {
                            if (prepareResult === result) finishPreparation() else dispatchMovement()
                        }
                    } else finishPreparation()
                }
            }
            "position" -> {
                prepared = current; section = current.section
                lastPosition = value
                val pending = movement
                if (pending != null && value.optString("requestId") == pending.value.optString("requestId") && !value.optBoolean("moving")) {
                    val mine = current.epoch
                    visualCommit {
                        if (movement !== pending) return@visualCommit
                        movementTimeout?.let(handler::removeCallbacks); movementTimeout = null
                        if (prepared?.epoch != mine || layoutRevision != incomingRevision) finishMovement()
                        else animateTarget { finishMovement() }
                    }
                }
            }
            "boundary", "windowBoundary" -> {
                emit(value)
                val pending = movement
                if (pending != null && value.optString("requestId") == pending.value.optString("requestId")) {
                    // Even an instant or sparse page needs to wait for the
                    // next chapter before draining accepted next/previous taps.
                    val direction = value.optInt("direction", 0)
                    val key = if (direction < 0) current.previousDocKey else current.nextDocKey
                    if ((turn != null || key != null) && hasContinuation(direction, current)) {
                        boundary = ReaderEpubBoundary(current.key, key)
                        boundaryTimeout = readerEpubTimeout(handler, web, 12000) { removeTurn(); dispatchMovement() }
                    }
                    finishMovement(keepTurn = boundary != null)
                }
                return
            }
            "turnRequest" -> {
                command(JSONObject().put("name", if (value.optInt("direction") < 0) "previous" else "next")
                    .put("docKey", current.key).put("contentRevision", current.revision), null)
                return
            }
            "error" -> { failPending(value.optString("code", "RENDER_FAILED"), value.optString("message", "EPUB 排版失败"), notify = false) }
        }
        emit(value)
    }

    private fun finishPreparation() {
        prepareTimeout?.let(handler::removeCallbacks); prepareTimeout = null
        val result = prepareResult
        prepareResult = null
        result?.success(null)
        dispatchMovement()
    }

    private fun visualCommit(complete: () -> Unit) {
        web.postVisualStateCallback(++sequence, object : WebView.VisualStateCallback() {
            override fun onComplete(requestId: Long) { if (!disposed) web.postOnAnimation { if (!disposed) complete() } }
        })
    }

    // Called only after the document's visual state callback. Some WebViews
    // still return an empty first draw. Keep the old page for at most one more
    // frame and never let a retry complete a different navigation.
    private fun animateTarget(complete: () -> Unit) {
        val overlay = turn
        if (overlay == null) { complete(); return }
        val revision = layoutRevision
        val epochAtCommit = epoch
        fun finish() {
            if (!disposed && turn === overlay) { removeTurn(); complete() }
        }
        // The document has committed. If drawing stops (e.g. Home during a
        // turn), settle the successful command rather than fail the document.
        presentationTimeout = Runnable(::finish).also { handler.postDelayed(it, 3000) }
        fun captureTarget(retry: Boolean) {
            if (disposed || turn !== overlay) return
            if (epoch != epochAtCommit || revision != layoutRevision || !ready || !web.isShown || web.windowVisibility != View.VISIBLE) {
                finish()
                return
            }
            val target = snapshots.capture(web, target = true, retryIdentical = retry)
            if (target == null) {
                if (retry) web.postOnAnimation { captureTarget(false) } else finish()
                return
            }
            if (movements.isNotEmpty()) overlay.expedite()
            overlay.showTarget(target, options.optLong("animationDurationMs", 240), ::finish)
        }
        captureTarget(true)
    }

    private fun finishMovement(keepTurn: Boolean = false) {
        movementTimeout?.let(handler::removeCallbacks); movementTimeout = null
        val pending = movement; movement = null
        if (!keepTurn) removeTurn()
        pending?.result?.success(null)
        if (!keepTurn) dispatchMovement()
    }

    private fun removeTurn() {
        boundaryTimeout?.let(handler::removeCallbacks); boundaryTimeout = null
        if (turn != null) web.invalidate()
        frame.turn = null
        boundary = null
        presentationTimeout?.let(handler::removeCallbacks); presentationTimeout = null
        handler.removeCallbacks(releaseSnapshots)
        handler.postDelayed(releaseSnapshots, 5000)
    }

    private fun cancelPending(code: String, message: String, keepBoundary: Boolean = false, next: Prepared? = null) {
        movementTimeout?.let(handler::removeCallbacks); movementTimeout = null
        prepareTimeout?.let(handler::removeCallbacks); prepareTimeout = null
        prepareResult?.error(code, message, null); prepareResult = null
        movement?.result?.error(code, message, null); movement = null
        val iter = movements.iterator()
        while (iter.hasNext()) {
            val queued = iter.next()
            if (keepBoundary && next != null && boundary?.carry(queued.value, next.key, next.revision) == true) continue
            iter.remove()
            queued.result?.error(code, message, null)
        }
        // A new preparation now owns its own timeout.
        boundaryTimeout?.let(handler::removeCallbacks); boundaryTimeout = null
        if (!keepBoundary) removeTurn()
    }

    private fun failPending(code: String, message: String, notify: Boolean = true) {
        ready = false; cancelPending(code, message)
        if (notify) nativeError(code, message)
    }
    private fun nativeError(code: String, message: String) = emit(JSONObject().put("type", "error").put("code", code).put("message", message))
    private fun emit(value: JSONObject) {
        if (disposed) return
        val current = prepared
        if (!value.has("docKey")) value.put("docKey", current?.key ?: "")
        if (!value.has("contentRevision")) value.put("contentRevision", current?.revision ?: 0)
        if (!value.has("layoutRevision")) value.put("layoutRevision", layoutRevision)
        if (!value.has("section")) value.put("section", current?.section ?: section)
        channel.invokeMethod("event", value.toString())
    }

    private fun resource(uri: Uri, mainFrame: Boolean): WebResourceResponse {
        fun denied() = WebResourceResponse("text/plain", "UTF-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        val local = uri.scheme == "https" && uri.host == host
        if (!local && uri.scheme != "epub-resource") return denied()
        val path = uri.path?.removePrefix("/") ?: return denied()
        if (local && path.startsWith("__reader_flutter_asset/")) {
            val asset = path.removePrefix("__reader_flutter_asset/")
            if (!Regex("^assets/images/bubble/para_bubble_(plain|users|author)_(small|normal|large)\\.webp$").matches(asset)) return denied()
            return try {
                WebResourceResponse("image/webp", null, 200, "OK", mapOf("Cache-Control" to "no-store"), context.assets.open("flutter_assets/$asset"))
            } catch (_: Exception) { denied() }
        }
        val current = prepared
        val window = preparedWindow
        val child = if (local && window != null) window.documents.find {
            path == sections[it.section] && uri.getQueryParameter("__fq_doc") == it.key && uri.getQueryParameter("__fq_revision") == it.revision.toString()
        } else null
        val body = when {
            mainFrame && local && window != null && path == "__reader_window" && uri.getQueryParameter("__fq_load") == window.epoch.toString() -> withViewport("<!DOCTYPE html><html><head></head><body></body></html>").toByteArray(Charsets.UTF_8)
            child != null && window != null -> withBootstrap(child, window.nonce).toByteArray(Charsets.UTF_8)
            mainFrame && local && window == null && current != null && path == sections.getOrNull(current.section) && uri.getQueryParameter("__fq_load") == current.epoch.toString() -> current.html.toByteArray(Charsets.UTF_8)
            else -> null
        }
        val file = if (body != null) null else try {
            if (local && uri.encodedPath?.startsWith("/__reader_asset/") == true) {
                val configured = File(Uri.decode(uri.encodedPath!!.removePrefix("/__reader_asset/"))).canonicalFile
                if (!configured.path.startsWith(appRoot.path + File.separator) || configured.path !in allowedPrivateAssets) return denied()
                configured
            } else if (local && (path == "__reader_font/body" || path == "__reader_font/title")) {
                val configured = File(options.optString(if (path.endsWith("title")) "titleFontPath" else "fontPath")).canonicalFile
                if (!configured.path.startsWith(appRoot.path + File.separator)) return denied()
                configured
            } else {
                val resolved = File(root, path).canonicalFile
                if (!resolved.path.startsWith(root.path + File.separator)) return denied()
                resolved
            }
        } catch (_: Exception) { return denied() }
        if (body == null && file?.isFile != true) return denied()
        val type = if (body != null) "text/html" else when (file!!.extension.lowercase()) {
            "xhtml", "html", "htm" -> "text/html"
            "css" -> "text/css"
            "svg" -> "image/svg+xml"
            "woff" -> "font/woff"
            "woff2" -> "font/woff2"
            "ttf" -> "font/ttf"
            "otf" -> "font/otf"
            else -> URLConnection.guessContentTypeFromName(file.name) ?: "application/octet-stream"
        }
        val scriptPolicy = if (child != null && window != null) "'nonce-${window.nonce}'" else "'none'"
        val framePolicy = if (mainFrame && window != null && path == "__reader_window") "'self'" else "'none'"
        val headers = mapOf(
            "Content-Security-Policy" to "default-src 'none'; img-src 'self' data: epub-resource:; style-src 'self' 'unsafe-inline'; font-src 'self' data:; script-src $scriptPolicy; connect-src 'none'; frame-src $framePolicy; media-src 'none'; base-uri 'none'; form-action 'none'",
            "Access-Control-Allow-Origin" to "https://$host", "Cache-Control" to "no-store",
        )
        return try { WebResourceResponse(type, if (type.startsWith("text/") || type.endsWith("xml")) "UTF-8" else null, 200, "OK", headers,
            if (body != null) ByteArrayInputStream(body) else FileInputStream(file!!)) }
        catch (_: Exception) { denied() }
    }

    override fun getView(): View = frame
    override fun dispose() {
        cancelPending("CLOSED", "EPUB 已关闭")
        allowedPrivateAssets = emptySet()
        disposed = true
        snapshots.clear()
        handler.removeCallbacksAndMessages(null)
        channel.setMethodCallHandler(null)
        web.stopLoading(); web.removeJavascriptInterface("FqReader")
        frame.removeAllViews(); web.destroy()
    }
}
