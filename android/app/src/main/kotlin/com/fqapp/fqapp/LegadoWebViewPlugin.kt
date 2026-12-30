package com.fqapp.fqapp

import android.annotation.SuppressLint
import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.SslErrorHandler
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONTokener
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicReference

/**
 * Visible interactive Android WebView host for Legado JSON book sources.
 *
 * Security & isolation invariants:
 * - Never calls `CookieManager.removeAllCookies()` or `WebStorage.deleteAllData()`,
 *   preserving the host app's real Fanqie account login state untouched.
 * - Strictly blocks reading, writing, or expiring cookies for Fanqie / Bytedance
 *   domains (`isProtectedHost`).
 * - Never automates, clicks through, or bypasses CAPTCHA / Cloudflare challenges:
 *   shows the real browser page so the human user can complete verification and
 *   tap "完成验证，提取当前页面".
 */
class LegadoWebViewPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private var binding: ActivityPluginBinding? = null
    private var dialog: Dialog? = null
    private var webView: WebView? = null
    private var pending: MethodChannel.Result? = null
    private val handler = Handler(Looper.getMainLooper())
    private var autoCaptureRunnable: Runnable? = null
    private var clearInjectedCookies: (() -> Unit)? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "fqapp/legado_webview")
        channel.setMethodCallHandler(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        finishCancelled()
        binding = null
    }

    override fun onDetachedFromActivity() = onDetachedFromActivityForConfigChanges()

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        finishCancelled()
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "fetch" -> startFetch(call, result)
            "cancel" -> {
                finishCancelled()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun startFetch(call: MethodCall, result: MethodChannel.Result) {
        val activity = binding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "应用窗口不可用，无法打开 WebView", null)
            return
        }
        if (pending != null) {
            result.error("BUSY", "另一个 Legado WebView 抓取窗口正在运行", null)
            return
        }

        val url = call.argument<String>("url").orEmpty().trim()
        val html = call.argument<String>("html").orEmpty()
        val method = call.argument<String>("method").orEmpty().uppercase().ifEmpty { "GET" }
        val body = call.argument<String>("body").orEmpty()
        val js = call.argument<String>("js").orEmpty().trim()
        val sourceRegexStr = call.argument<String>("sourceRegex").orEmpty().trim()
        val delayMs = (call.argument<Number>("webViewDelayTime")?.toLong() ?: 0L)
            .coerceIn(0L, 30_000L).takeIf { it > 0 } ?: 900L
        val titleText = call.argument<String>("title").orEmpty().ifEmpty { "Legado WebView 抓取" }
        val initialCookie = call.argument<String>("initialCookie").orEmpty().trim()
        val interactive = call.argument<Boolean>("interactive") == true
        val rawHeaders = call.argument<Map<*, *>>("headers").orEmpty()
        val headers = mutableMapOf<String, String>()
        for ((k, v) in rawHeaders) {
            if (k != null && v != null) {
                headers[k.toString()] = v.toString()
            }
        }

        if (url.isEmpty() && html.isEmpty()) {
            result.error("BAD_ARGUMENT", "url 与 html 不能同时为空", null)
            return
        }

        val sourceRegex = try {
            sourceRegexStr.takeIf { it.isNotEmpty() }?.let { Regex(it) }
        } catch (_: IllegalArgumentException) {
            result.error("BAD_ARGUMENT", "书源资源地址正则表达式无效", null)
            return
        }

        pending = result
        val matchedOverrideUrl = AtomicReference<String?>(null)
        fun matchResource(resource: String) {
            if (sourceRegex == null || matchedOverrideUrl.get() != null) return
            if (!resource.startsWith("https://") && !resource.startsWith("http://")) return
            if (!isProtectedHost(resource) && sourceRegex.containsMatchIn(resource)) {
                matchedOverrideUrl.compareAndSet(null, resource)
            }
        }
        var mainStatus = 0
        var captured = false
        var pageNumber = 0L
        var startedUrl: String? = null

        // Inject ONLY this source's isolated cookies for this specific non-protected URL.
        val cookieManager = CookieManager.getInstance()
        cookieManager.setAcceptCookie(true)
        val injectedCookieNames = mutableSetOf<String>()
        clearInjectedCookies = {
            if (injectedCookieNames.isNotEmpty()) {
                expireCookiesForNonProtectedUrl(url, "", injectedCookieNames)
            }
        }
        if (url.isNotEmpty() && !isProtectedHost(url) && initialCookie.isNotEmpty()) {
            for (part in initialCookie.split(";")) {
                val trimmed = part.trim()
                val eq = trimmed.indexOf('=')
                if (eq > 0) {
                    val name = trimmed.substring(0, eq).trim()
                    if (name.isNotEmpty()) {
                        injectedCookieNames.add(name)
                        cookieManager.setCookie(url, "$trimmed; Path=/")
                    }
                }
            }
            cookieManager.flush()
        }

        fun dp(value: Int) = (value * activity.resources.displayMetrics.density).toInt()
        val dark = activity.resources.configuration.uiMode and
            android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        val canvas = Color.parseColor(if (dark) "#151517" else "#F6F6F6")
        val ink = Color.parseColor(if (dark) "#F5F1EB" else "#262522")
        val muted = Color.parseColor(if (dark) "#A7A39E" else "#706C66")
        val accent = Color.parseColor("#1D6F5F")

        val layout = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(canvas)
            fitsSystemWindows = true
        }

        val toolbar = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(4), dp(8), dp(4))
        }

        fun textButton(label: String, action: () -> Unit) = Button(activity).apply {
            text = label
            isAllCaps = false
            setTextColor(ink)
            textSize = 13f
            setBackgroundColor(Color.TRANSPARENT)
            minWidth = dp(48)
            minimumHeight = dp(44)
            setOnClickListener { action() }
        }

        val hint = TextView(activity).apply {
            text = if (interactive) {
                "正在真实浏览器中打开页面；如遇 Cloudflare / 人机验证，请直接操作完成后点击下方按钮。"
            } else {
                "正在真实 WebView 中渲染页面；如遇人机验证请直接操作，完成后点击下方「提取当前页面」。"
            }
            setTextColor(muted)
            textSize = 12f
            setPadding(dp(16), dp(2), dp(16), dp(8))
        }

        val progress = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            isIndeterminate = true
        }

        fun captureAndFinish(browser: WebView) {
            if (captured || pending !== result || webView !== browser) return
            captured = true
            autoCaptureRunnable?.let { handler.removeCallbacks(it) }
            autoCaptureRunnable = null

            val page = pageNumber
            val finalUrl = browser.url.orEmpty().ifEmpty { url }
            browser.evaluateJavascript("(function(){return document.documentElement ? document.documentElement.outerHTML : '';})()") { rawHtml ->
                if (pending !== result || webView !== browser || page != pageNumber) return@evaluateJavascript
                val decodedHtml = decodeJsString(rawHtml)
                if (js.isNotEmpty()) {
                    browser.evaluateJavascript(js) jsCallback@{ rawJs ->
                        if (pending !== result || webView !== browser || page != pageNumber) return@jsCallback
                        val decodedJs = decodeJsString(rawJs)
                        completeWithPayload(
                            finalUrl = finalUrl,
                            sourceUrl = url,
                            html = decodedHtml,
                            jsResult = decodedJs,
                            overrideUrl = matchedOverrideUrl.get().orEmpty(),
                            statusCode = mainStatus,
                            injectedNames = injectedCookieNames,
                        )
                    }
                } else {
                    completeWithPayload(
                        finalUrl = finalUrl,
                        sourceUrl = url,
                        html = decodedHtml,
                        jsResult = "",
                        overrideUrl = matchedOverrideUrl.get().orEmpty(),
                        statusCode = mainStatus,
                        injectedNames = injectedCookieNames,
                    )
                }
            }
        }

        val browser = WebView(activity).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            settings.setSupportZoom(true)
            settings.builtInZoomControls = true
            settings.displayZoomControls = false
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            settings.cacheMode = WebSettings.LOAD_DEFAULT
            val customUa = headers.entries.firstOrNull { it.key.equals("User-Agent", true) }?.value
            if (!customUa.isNullOrBlank()) {
                settings.userAgentString = customUa
            } else {
                settings.userAgentString =
                    "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"
            }

            webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(
                    view: WebView,
                    request: WebResourceRequest,
                ): WebResourceResponse? {
                    val reqUrl = request.url?.toString().orEmpty()
                    if (!request.isForMainFrame) matchResource(reqUrl)
                    return super.shouldInterceptRequest(view, request)
                }

                override fun shouldOverrideUrlLoading(
                    view: WebView,
                    request: WebResourceRequest,
                ): Boolean {
                    val reqUrl = request.url?.toString().orEmpty()
                    matchResource(reqUrl)
                    return !(reqUrl.startsWith("http://") || reqUrl.startsWith("https://"))
                }

                override fun onPageStarted(view: WebView, pageUrl: String?, favicon: Bitmap?) {
                    if (pending !== result || webView !== view) return
                    // A redirect can start while DOM or JS evaluation is in flight.
                    pageNumber++
                    startedUrl = pageUrl
                    captured = false
                    mainStatus = 0
                    progress.visibility = View.VISIBLE
                    autoCaptureRunnable?.let { handler.removeCallbacks(it) }
                }

                override fun onReceivedHttpError(
                    view: WebView,
                    request: WebResourceRequest,
                    errorResponse: WebResourceResponse,
                ) {
                    if (request.isForMainFrame) mainStatus = errorResponse.statusCode
                }

                override fun onPageFinished(view: WebView, pageUrl: String?) {
                    if (captured || pending !== result || webView !== view) return
                    // A dynamic page may change its URL via history.replaceState.
                    if (pageUrl != null && pageUrl != startedUrl && pageUrl != view.url) return
                    val page = pageNumber
                    progress.visibility = View.GONE
                    CookieManager.getInstance().flush()

                    // Check if the rendered page is a human/Cloudflare challenge interstitial.
                    // Never attempt to bypass or click challenges — keep visible UI open for user!
                    view.evaluateJavascript(
                        "(function(){return JSON.stringify({t: document.title || '', b: (document.body && document.body.innerText ? document.body.innerText.slice(0, 600) : ''), h: (document.documentElement ? document.documentElement.outerHTML.slice(0, 1500) : '')});})()"
                    ) { infoRaw ->
                        if (captured || pending !== result || webView !== view || pageNumber != page) return@evaluateJavascript
                        val infoText = decodeJsString(infoRaw)
                        val isChallenge = looksLikeChallengePage(infoText)
                        if (isChallenge) {
                            hint.text = "检测到站点安全/人机验证，请在下方直接完成验证，通过后点击「完成验证，提取当前页面」。"
                        } else if (!interactive) {
                            // Clean non-challenge page loaded: wait briefly for dynamic JS DOM, then capture.
                            val task = Runnable {
                                if (!captured && pending === result && webView === view && pageNumber == page) {
                                    captureAndFinish(view)
                                }
                            }
                            autoCaptureRunnable?.let { handler.removeCallbacks(it) }
                            autoCaptureRunnable = task
                            handler.postDelayed(task, delayMs)
                        } else {
                            hint.text = "页面已加载完成（${pageUrl.orEmpty()}），确认内容后可点击「完成验证，提取当前页面」。"
                        }
                    }
                }

                override fun onReceivedSslError(
                    view: WebView,
                    handler: SslErrorHandler,
                    error: SslError,
                ) {
                    handler.cancel()
                    progress.visibility = View.GONE
                    hint.text = "站点 SSL 证书校验失败，请取消或更换书源。"
                }
            }
        }
        cookieManager.setAcceptThirdPartyCookies(browser, true)
        webView = browser

        toolbar.addView(textButton("取消") { finishCancelled() })
        toolbar.addView(
            TextView(activity).apply {
                text = titleText
                textSize = 16f
                setTextColor(ink)
                setTypeface(typeface, Typeface.BOLD)
                gravity = Gravity.CENTER
                maxLines = 1
            },
            LinearLayout.LayoutParams(0, dp(44), 1f),
        )
        toolbar.addView(textButton("刷新") { browser.reload() })
        layout.addView(toolbar)
        layout.addView(hint)
        layout.addView(
            progress,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(2)),
        )
        layout.addView(
            browser,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f),
        )

        val footer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(8), dp(16), dp(12))
        }
        footer.addView(
            Button(activity).apply {
                text = "完成验证，提取当前页面"
                isAllCaps = false
                textSize = 15f
                setTextColor(Color.WHITE)
                minimumHeight = dp(48)
                background = GradientDrawable().apply {
                    setColor(accent)
                    cornerRadius = dp(12).toFloat()
                }
                setOnClickListener { captureAndFinish(browser) }
            },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT),
        )
        layout.addView(footer)

        val dlg = Dialog(activity, android.R.style.Theme_DeviceDefault_NoActionBar_Fullscreen).apply {
            setContentView(layout)
            setCancelable(true)
            setOnCancelListener { finishCancelled() }
            window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        dialog = dlg
        dlg.show()

        if (html.isNotEmpty()) {
            browser.loadDataWithBaseURL(
                url.ifEmpty { "about:blank" },
                html,
                "text/html",
                "UTF-8",
                null,
            )
        } else if (method == "POST") {
            browser.postUrl(url, body.toByteArray(StandardCharsets.UTF_8))
        } else {
            val extraHeaders = headers.filterKeys { !it.equals("User-Agent", true) }
            if (extraHeaders.isEmpty()) {
                browser.loadUrl(url)
            } else {
                browser.loadUrl(url, extraHeaders)
            }
        }
    }

    private fun completeWithPayload(
        finalUrl: String,
        sourceUrl: String,
        html: String,
        jsResult: String,
        overrideUrl: String,
        statusCode: Int,
        injectedNames: Set<String>,
    ) {
        val cookieManager = CookieManager.getInstance()
        cookieManager.flush()
        val capturedCookie = if (finalUrl.isNotEmpty() && !isProtectedHost(finalUrl)) {
            cookieManager.getCookie(finalUrl).orEmpty()
        } else if (sourceUrl.isNotEmpty() && !isProtectedHost(sourceUrl)) {
            cookieManager.getCookie(sourceUrl).orEmpty()
        } else {
            ""
        }

        // Expire ONLY this Legado source's cookies on its non-protected host so
        // different Legado sources stay isolated while host Fanqie cookies stay untouched.
        expireCookiesForNonProtectedUrl(finalUrl, capturedCookie, injectedNames)
        if (sourceUrl.isNotEmpty() && sourceUrl != finalUrl) {
            expireCookiesForNonProtectedUrl(sourceUrl, capturedCookie, injectedNames)
        }

        val payload = hashMapOf<String, Any>(
            "url" to finalUrl,
            "html" to html,
            "cookie" to capturedCookie,
            "jsResult" to jsResult,
            "overrideUrl" to overrideUrl,
            "statusCode" to statusCode,
        )
        val callback = pending
        pending = null
        clearInjectedCookies = null
        cleanupUi()
        callback?.success(payload)
    }

    private fun expireCookiesForNonProtectedUrl(
        targetUrl: String,
        cookieHeader: String,
        extraNames: Set<String>,
    ) {
        if (targetUrl.isEmpty() || isProtectedHost(targetUrl)) return
        val cm = CookieManager.getInstance()
        val names = mutableSetOf<String>()
        names.addAll(extraNames)
        for (part in cookieHeader.split(";")) {
            val eq = part.indexOf('=')
            if (eq > 0) {
                val n = part.substring(0, eq).trim()
                if (n.isNotEmpty()) names.add(n)
            }
        }
        for (n in names) {
            cm.setCookie(targetUrl, "$n=; Max-Age=0; Path=/")
        }
        cm.flush()
    }

    private fun finishCancelled() {
        val callback = pending
        pending = null
        clearInjectedCookies?.invoke()
        clearInjectedCookies = null
        cleanupUi()
        callback?.error("CANCELLED", "用户取消了 WebView 抓取", null)
    }

    private fun cleanupUi() {
        autoCaptureRunnable?.let { handler.removeCallbacks(it) }
        autoCaptureRunnable = null
        webView?.apply {
            stopLoading()
            webViewClient = WebViewClient()
            (parent as? ViewGroup)?.removeView(this)
            removeAllViews()
            destroy()
        }
        webView = null
        dialog?.dismiss()
        dialog = null
    }

    private fun decodeJsString(raw: String?): String {
        if (raw == null || raw == "null" || raw == "undefined") return ""
        return runCatching {
            val parsed = JSONTokener(raw).nextValue()
            if (parsed == null || parsed == org.json.JSONObject.NULL) "" else parsed.toString()
        }.getOrDefault(raw)
    }

    private fun looksLikeChallengePage(text: String): Boolean {
        val low = text.lowercase()
        return low.contains("just a moment") ||
            low.contains("cf-browser-verification") ||
            low.contains("challenge-platform") ||
            low.contains("challenges.cloudflare.com") ||
            low.contains("cf-turnstile") ||
            low.contains("hcaptcha") ||
            low.contains("recaptcha") ||
            low.contains("verify you are human") ||
            low.contains("checking your browser") ||
            text.contains("人机验证") ||
            text.contains("确认您是真人") ||
            text.contains("安全验证")
    }

    private fun isProtectedHost(rawUrl: String): Boolean {
        val host = runCatching { Uri.parse(rawUrl).host.orEmpty().lowercase() }.getOrDefault("")
        if (host.isEmpty()) return false
        return PROTECTED_HOSTS.any { host == it || host.endsWith(".$it") }
    }

    companion object {
        private val PROTECTED_HOSTS = listOf(
            "fanqienovel.com",
            "fqnovel.com",
            "snssdk.com",
            "bytedance.com",
            "toutiao.com",
            "douyin.com",
        )
    }
}
