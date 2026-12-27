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
import java.util.concurrent.TimeUnit

/** Only explicit model installation uses the network. Speech stays on device, using local files or clear playback PCM. */
class OfflineTranscriptPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var active: String? = null
    @Volatile private var anchorMs = 0L
    @Volatile private var visible = false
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
            "priority" -> {
                if (active == id) {
                    call.argument<Number>("anchor")?.let { anchorMs = it.toLong() }
                    call.argument<Boolean>("visible")?.let { visible = it }
                }
                return result.success(null)
            }
            "cached", "recognize", "listen", "install" -> Unit
            else -> return result.notImplemented()
        }
        if (id == null) return result.error("invalid", "缺少任务编号", null)
        val cached = call.method == "cached"
        if (!cached && active != null) return result.error("busy", "已有离线任务正在执行", null)
        if (cached && active != null) return result.success(null)
        if (!cached) {
            active = id
            anchorMs = call.argument<Number>("anchor")?.toLong() ?: 0L
            visible = call.argument<Boolean>("visible") ?: false
        }
        val playerId = call.argument<Number>("playerId")?.toInt()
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
                val publish = { data: String ->
                    main.post {
                        if (attached && active == id) channel.invokeMethod("partial", mapOf("id" to id, "data" to data))
                    }
                    Unit
                }
                if (call.method == "listen") {
                    // Old live snapshots included Media3's renderer offset.
                    val key = hash("$modelName|stream-v2|${requireNotNull(stamp)}")
                    val work = TranscriptWork(File(context.cacheDir, "listen-$key.live"))
                    val stream = LiveSpeech(requireNotNull(playerId))
                    checkRunning()
                    LiveSpeech.current = stream
                    try {
                        publish(work.snapshot())
                        stream.consumeSessions(checkRunning) { first ->
                            listen(stream, first, work, checkRunning, publish)
                        }
                    } finally {
                        if (LiveSpeech.current === stream) LiveSpeech.current = null
                    }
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
                val work = TranscriptWork(File(context.cacheDir, "listen-$key.work"))
                publish(work.snapshot())
                recognize(audio, work, checkRunning, publish)
                checkRunning()
                val json = work.snapshot()
                val tmp = File(context.cacheDir, "listen-$key.tmp")
                try {
                    tmp.writeText(json)
                    check(tmp.renameTo(cache))
                    work.clear()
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

    private fun hash(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray()).joinToString("") { "%02x".format(it) }

    private fun listen(stream: LiveSpeech, first: SpeechFrame, work: TranscriptWork, checkRunning: () -> Unit, publish: (String) -> Unit) {
        Model(modelDir.path).use { model ->
            var recognizer: Recognizer? = null
            var rate = 0
            var start = 0L
            var end = 0L
            var initial: SpeechFrame? = first
            var lastFrame = SystemClock.elapsedRealtime()
            fun flush() {
                val engine = recognizer ?: return
                recognizer = null
                val segment = JSONArray()
                engine.use { append(segment, it.finalResult, start / 1000) }
                if (segment.length() > 0) publish(work.merge(start / 1000, end / 1000, segment))
            }
            try {
                while (true) {
                    checkRunning()
                    val frame = initial ?: stream.frames.poll(250, TimeUnit.MILLISECONDS)
                    initial = null
                    if (frame == null) {
                        flush()
                        if (SystemClock.elapsedRealtime() - lastFrame > 15000) break
                        continue
                    }
                    lastFrame = SystemClock.elapsedRealtime()
                    if (rate != frame.rate || kotlin.math.abs(frame.startUs - end) > 100000) flush()
                    val engine = recognizer ?: Recognizer(model, frame.rate.toFloat()).also {
                        rate = frame.rate
                        start = frame.startUs
                        it.setWords(true)
                        recognizer = it
                    }
                    end = frame.startUs + frame.samples.size * 1000000L / rate
                    val boundary = engine.acceptWaveForm(frame.samples, frame.samples.size)
                    if (boundary || end - start >= (if (visible) 3000000L else 6000000L)) flush()
                }
            } finally {
                flush()
            }
        }
    }

    private fun recognize(audio: File, work: TranscriptWork, checkRunning: () -> Unit, publish: (String) -> Unit) {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(audio.path)
            val index = (0 until extractor.trackCount).first {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            extractor.selectTrack(index)
            val format = extractor.getTrackFormat(index)
            val type = requireNotNull(format.getString(MediaFormat.KEY_MIME))
            val window = TranscriptWork.WINDOW_MS
            val duration = if (format.containsKey(MediaFormat.KEY_DURATION))
                format.getLong(MediaFormat.KEY_DURATION) / 1000 else 0L
            val count = if (duration > 0) ((duration - 1) / window + 1).toInt() else 1
            val codec = MediaCodec.createDecoderByType(type)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                checkRunning()
                Model(modelDir.path).use { model ->
                    var first = true
                    while (true) {
                        checkRunning()
                        val block = TranscriptWork.next(anchorMs, count, work.completed) ?: break
                        val start = block * window
                        val end = if (block == count - 1) Long.MAX_VALUE else start + window
                        if (count > 1) extractor.seekTo(start * 1000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                        // Flushing before the first output can discard codec
                        // initialization data (e.g. the AAC AudioSpecificConfig).
                        if (!first) codec.flush()
                        first = false
                        val words = JSONArray()
                        var engine: Recognizer? = null
                        var base = start
                        try {
                            decode(extractor, codec, checkRunning, end) { pcm, rate, time ->
                                if (time >= start && time < end) {
                                    val reader = engine ?: Recognizer(model, rate.toFloat()).also {
                                        base = time
                                        it.setWords(true)
                                        engine = it
                                    }
                                    if (reader.acceptWaveForm(pcm, pcm.size)) append(words, reader.result, base)
                                }
                            }
                            engine?.let { append(words, it.finalResult, base) }
                        } finally {
                            engine?.close()
                        }
                        checkRunning()
                        work.completed.add(block)
                        publish(work.merge(start, end, words))
                        if (!visible) Thread.sleep(100)
                    }
                }
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun append(cues: JSONArray, segment: String, base: Long) {
        val words = JSONObject(segment).optJSONArray("result") ?: return
        for (i in 0 until words.length()) {
            val word = words.getJSONObject(i)
            val text = word.optString("word").trim()
            if (text.isNotEmpty()) cues.put(JSONArray().put(base + (word.getDouble("start") * 1000).toLong()).put(text))
        }
    }

    private fun decode(
        source: MediaExtractor,
        codec: MediaCodec,
        checkRunning: () -> Unit,
        endMs: Long,
        consume: (ShortArray, Int, Long) -> Unit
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
                    val size = if (source.sampleTime / 1000 >= endMs) -1 else source.readSampleData(requireNotNull(codec.getInputBuffer(slot)), 0)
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
                    consume(mono, rate, info.presentationTimeUs / 1000)
                }
            } finally {
                codec.releaseOutputBuffer(slot, false)
            }
            last = SystemClock.elapsedRealtime()
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }
}
