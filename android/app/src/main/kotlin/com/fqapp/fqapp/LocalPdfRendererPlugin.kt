package com.fqapp.fqapp

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Local Android PDF renderer backed by platform [PdfRenderer] (API 21+).
 * Renders physical pages to opaque RGBA pixels on a dedicated single-thread executor
 * without altering the source PDF file.
 */
class LocalPdfRendererPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    // Only touched on the render worker. PdfRenderer owns its descriptor.
    private var document: PdfRenderer? = null
    private var documentFile: File? = null
    private var modified = 0L
    private var length = 0L

    private fun closeDocument() {
        val old = document
        document = null
        documentFile = null
        old?.close()
    }

    private fun rendererFor(path: String): PdfRenderer {
        val file = validatePdfFile(path)
        val stamp = file.lastModified()
        val size = file.length()
        document?.let {
            if (file == documentFile && modified == stamp && length == size) return it
        }
        closeDocument()
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        val opened = try {
            PdfRenderer(descriptor)
        } catch (error: Throwable) {
            descriptor.close()
            throw error
        }
        document = opened
        documentFile = file
        length = size
        modified = stamp
        return opened
    }

    private val renderExecutor = Executors.newSingleThreadExecutor()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "fqapp/pdf_renderer")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        renderExecutor.execute { closeDocument() }
        renderExecutor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "inspectPdf" -> handleInspect(call, result)
            "renderPage" -> handleRenderPage(call, result)
            "closePdf" -> {
                val path = call.argument<String>("path")
                renderExecutor.execute {
                    if (documentFile?.path == path) closeDocument()
                    result.success(null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun handleInspect(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")?.trim().orEmpty()
        if (path.isEmpty()) {
            result.error("PDF_INVALID", "PDF 文件路径无效", null)
            return
        }
        renderExecutor.execute {
            val outcome = runCatching {
                mapOf("pageCount" to rendererFor(path).pageCount)
            }
            deliverOutcome(result, outcome)
        }
    }

    private fun handleRenderPage(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")?.trim().orEmpty()
        val pageIndex = call.argument<Int>("pageIndex") ?: -1
        val requestedWidth = call.argument<Int>("targetWidth") ?: 1080
        if (path.isEmpty() || pageIndex < 0) {
            result.error("PDF_INVALID", "PDF 页码或路径参数无效", null)
            return
        }
        val targetWidth = requestedWidth.coerceIn(240, 2400)
        renderExecutor.execute {
            val outcome = runCatching {
                val renderer = rendererFor(path)
                val count = renderer.pageCount
                if (count <= 0) {
                    throw IllegalStateException("PDF 不包含可渲染页面")
                }
                if (pageIndex >= count) {
                    throw IndexOutOfBoundsException("页码超出范围：${pageIndex + 1}/$count")
                }
                renderer.openPage(pageIndex).use { page ->
                    val srcW = max(1, page.width)
                    val srcH = max(1, page.height)
                    val width = targetWidth
                    val height = max(1, (srcH.toDouble() * width / srcW.toDouble()).roundToInt())
                        .coerceAtMost(4096)
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    try {
                        Canvas(bitmap).drawColor(Color.WHITE)
                        page.render(
                            bitmap,
                            null,
                            null,
                            PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                        )
                        // Android ARGB_8888 packs R in the low byte on little-endian hosts.
                        val pixels = ByteBuffer.allocate(bitmap.byteCount)
                        bitmap.copyPixelsToBuffer(pixels)
                        mapOf(
                            "bytes" to pixels.array(),
                            "rgbaStride" to bitmap.rowBytes,
                            "width" to width,
                            "height" to height,
                            "pageCount" to count,
                        )
                    } finally {
                        bitmap.recycle()
                    }
                }
            }
            deliverOutcome(result, outcome)
        }
    }

    private fun validatePdfFile(path: String): File {
        val file = File(path)
        if (!file.isFile || !file.canRead()) {
            throw IllegalArgumentException("本地 PDF 文件不存在或无法读取")
        }
        return file
    }

    private fun deliverOutcome(result: MethodChannel.Result, outcome: Result<Map<String, Any>>) {
        // MethodChannel.Result supports background replies. Encode pixels here.
        outcome.fold(
            onSuccess = { result.success(it) },
            onFailure = { err ->
                when (err) {
                    is SecurityException -> result.error(
                        "PDF_ENCRYPTED",
                        "此 PDF 已加密或受密码保护，暂不支持打开",
                        null,
                    )
                    is IndexOutOfBoundsException -> result.error(
                        "PDF_PAGE_OUT_OF_RANGE",
                        err.message ?: "PDF 页码超出范围",
                        null,
                    )
                    else -> result.error(
                        "PDF_INVALID",
                        err.message ?: "PDF 文件损坏或格式不受支持",
                        null,
                    )
                }
            },
        )
    }
}
