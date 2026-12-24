package com.fqapp.fqapp

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import java.net.URL
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream

/** Only explicit model installation uses the network. Recognition reads a completed local file. */
class OfflineTranscriptPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var active: String? = null
    private var attached = false
    private val modelName = "vosk-model-small-cn-0.22"
    private val modelDir get() = File(context.noBackupFilesDir, modelName)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/offline_transcript")
        attached = true
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        active = null
        channel.setMethodCallHandler(null)
        worker.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        when (call.method) {
            "installed" -> return result.success(modelDir.isDirectory)
            "cancel" -> {
                if (active == id) active = null
                return result.success(null)
            }
            "cached", "recognize", "install" -> Unit
            else -> return result.notImplemented()
        }
        if (id == null) return result.error("invalid", "缺少任务编号", null)
        val cached = call.method == "cached"
        if (!cached && active != null) return result.error("busy", "已有离线任务正在执行", null)
        if (!cached) active = id
        val path = call.argument<String>("path")
        val bytes = call.argument<Number>("bytes")?.toLong()
        val stamp = call.argument<String>("stamp")
        worker.execute {
            val outcome = runCatching {
                val checkRunning = { if (active != id) throw CancellationException() }
                if (call.method == "install") {
                    if (!modelDir.isDirectory) install(checkRunning)
                    return@runCatching null
                }
                val audio = File(requireNotNull(path)).canonicalFile
                val root = File(context.filesDir, "offline-audio").canonicalFile
                require(audio.startsWith(root) && audio.isFile && audio.length() == bytes)
                val key = MessageDigest.getInstance("SHA-256")
                    .digest("$modelName|$stamp|$audio|$bytes|${audio.lastModified()}".toByteArray())
                    .joinToString("") { "%02x".format(it) }
                val cache = File(context.cacheDir, "listen-$key.json")
                if (cache.isFile) return@runCatching cache.readText()
                if (cached) return@runCatching null
                checkRunning()
                val cues = recognize(audio, checkRunning)
                checkRunning()
                if (cues.length() == 0) return@runCatching null
                val json = cues.toString()
                val tmp = File(context.cacheDir, "listen-$key.tmp")
                try {
                    tmp.writeText(json)
                    check(tmp.renameTo(cache))
                } finally {
                    tmp.delete()
                }
                json
            }
            main.post {
                if (attached) {
                    val cancelled = !cached && active != id
                    if (!cached && active == id) active = null
                    when {
                        cancelled -> result.error("cancelled", "已停止", null)
                        outcome.isFailure -> result.error("offline_failed", "离线任务失败", null)
                        else -> result.success(outcome.getOrNull())
                    }
                }
            }
        }
    }

    private fun install(checkRunning: () -> Unit) {
        val archive = File.createTempFile("vosk", ".zip", context.cacheDir)
        val staging = File(context.noBackupFilesDir, "$modelName.partial")
        try {
            checkRunning()
            val connection = URL("https://alphacephei.com/vosk/models/$modelName.zip").openConnection()
            connection.connectTimeout = 15000
            connection.readTimeout = 30000
            // Pin the exact Chinese model archive published by Alpha Cephei.
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(65536)
            connection.getInputStream().buffered().use { input ->
                archive.outputStream().use { output ->
                    var total = 0L
                    while (true) {
                        checkRunning()
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        require(total <= 43898754L)
                        digest.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                    }
                    require(total == 43898754L)
                }
            }
            require(digest.digest().joinToString("") { "%02x".format(it) } ==
                "3af8b0e7e0f835ae9d414ce5df580237a3cfb08d586c9fbbb0f7ff29ad5b14ba")
            if (staging.exists()) check(staging.deleteRecursively())
            check(staging.mkdirs())
            ZipInputStream(archive.inputStream().buffered()).use { zip ->
                var unpacked = 0L
                while (true) {
                    checkRunning()
                    val entry = zip.nextEntry ?: break
                    require(entry.name.startsWith("$modelName/"))
                    if (entry.isDirectory) continue
                    val file = File(staging, entry.name.removePrefix("$modelName/")).canonicalFile
                    require(file.startsWith(staging.canonicalFile))
                    file.parentFile?.mkdirs()
                    file.outputStream().use { output ->
                        while (true) {
                            checkRunning()
                            val read = zip.read(buffer)
                            if (read < 0) break
                            unpacked += read
                            require(unpacked < 200_000_000)
                            output.write(buffer, 0, read)
                        }
                    }
                }
            }
            require(File(staging, "am/final.mdl").isFile)
            checkRunning()
            check(staging.renameTo(modelDir))
        } finally {
            archive.delete()
            if (staging.exists()) staging.deleteRecursively()
        }
    }

    private fun recognize(audio: File, checkRunning: () -> Unit): JSONArray {
        val cues = JSONArray()
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(audio.path)
            val index = (0 until extractor.trackCount).first {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            extractor.selectTrack(index)
            val format = extractor.getTrackFormat(index)
            val type = requireNotNull(format.getString(MediaFormat.KEY_MIME))
            val codec = MediaCodec.createDecoderByType(type)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                checkRunning()
                Model(modelDir.path).use { model ->
                    var recognizer: Recognizer? = null
                    try {
                        decode(extractor, codec, checkRunning) { pcm, rate ->
                            val engine = recognizer ?: Recognizer(model, rate.toFloat()).also {
                                it.setWords(true)
                                recognizer = it
                            }
                            if (engine.acceptWaveForm(pcm, pcm.size)) append(cues, engine.result)
                        }
                        recognizer?.let { append(cues, it.finalResult) }
                    } finally {
                        recognizer?.close()
                    }
                }
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
        return cues
    }

    private fun append(cues: JSONArray, segment: String) {
        val words = JSONObject(segment).optJSONArray("result") ?: return
        for (i in 0 until words.length()) {
            val word = words.getJSONObject(i)
            val text = word.optString("word").trim()
            if (text.isNotEmpty()) cues.put(JSONArray().put((word.getDouble("start") * 1000).toLong()).put(text))
        }
    }

    private fun decode(
        source: MediaExtractor,
        codec: MediaCodec,
        checkRunning: () -> Unit,
        consume: (ShortArray, Int) -> Unit
    ) {
        var end = false
        val info = MediaCodec.BufferInfo()
        var last = SystemClock.elapsedRealtime()
        while (true) {
            checkRunning()
            check(SystemClock.elapsedRealtime() - last < 30000)
            if (!end) {
                val slot = codec.dequeueInputBuffer(10000)
                if (slot >= 0) {
                    val size = source.readSampleData(requireNotNull(codec.getInputBuffer(slot)), 0)
                    if (size < 0) {
                        end = true
                        codec.queueInputBuffer(slot, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    } else {
                        codec.queueInputBuffer(slot, 0, size, source.sampleTime, 0)
                        source.advance()
                    }
                }
            }
            val slot = codec.dequeueOutputBuffer(info, 10000)
            if (slot < 0) continue
            try {
                if (info.size > 0) {
                    val format = codec.outputFormat
                    val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    require(channels in 1..8 && rate >= 16000)
                    require(!format.containsKey(MediaFormat.KEY_PCM_ENCODING) ||
                        format.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_16BIT)
                    val pcm = requireNotNull(codec.getOutputBuffer(slot)).order(ByteOrder.nativeOrder()).asShortBuffer()
                    val mono = ShortArray(pcm.remaining() / channels) {
                        var sum = 0
                        repeat(channels) { sum += pcm.get().toInt() }
                        (sum / channels).toShort()
                    }
                    consume(mono, rate)
                }
            } finally {
                codec.releaseOutputBuffer(slot, false)
            }
            last = SystemClock.elapsedRealtime()
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }
}
