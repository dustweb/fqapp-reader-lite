package com.fqapp.fqapp

import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import kotlin.math.sin

// Note: .agents/notes/implemented/feature/2026-10-15-system-tts.md
// One engine belongs to the app listening session, never to an Activity/page.

/** 身份脉冲的时长：足以让系统把本应用记为出声者即可，见 [SystemTtsPlugin.playIdentityPulse]。 */
private const val PULSE_DURATION_MS = 80
/** 身份脉冲的兜底释放时间；不依赖 marker 回调，避免异常路径泄漏 AudioTrack。 */
private const val PULSE_RELEASE_DELAY_MS = 350L
/** 在线引擎长时间没有回调且不再 isSpeaking 时，认为它已经卡死。 */
private const val TTS_STALL_TIMEOUT_MS = 60_000L
private const val TTS_STALL_POLL_MS = 15_000L

class SystemTtsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var tts: TextToSpeech? = null
    private var currentEngine: String? = null
    private var speechRate = 1f
    private var speechPitch = 1f
    private var shaping = false
    private lateinit var resolveAsset: (String) -> String
    private var mixRequest: String? = null
    private val music = NarrationLoop(setOf("dawn", "night", "mist"), ::onMixFailure)
    private val ambience = NarrationLoop(setOf("rain", "surf", "grove"), ::onMixFailure)

    private fun onMixFailure() {
        silenceMix()
        sink?.success(mapOf("type" to "mixError", "request" to mixRequest))
    }

    private fun silenceMix() {
        music.release()
        ambience.release()
    }
    private var levels = SpeechLevelMeter()
    private var previewTts: TextToSpeech? = null
    private var pending: MethodChannel.Result? = null
    private var timeout: Runnable? = null
    private var generation = 0
    private val utterances = TtsUtteranceQueue()
    private var ready = false
    private var focusRequest: AudioFocusRequest? = null
    private var focusListener: AudioManager.OnAudioFocusChangeListener? = null
    private var focusEpoch = 0
    // focusListener 只表示“曾经申请过”；临时丢失焦点后它仍然存在，不能拿它
    // 当作当前真的持有焦点，否则恢复朗读会在没有焦点时静默播放。
    private var focusGranted = false
    // 电话等临时抢焦点时置位：焦点交还（GAIN）后通知 Dart 自动续播。
    // 永久丢失（LOSS）走 interrupt 全停，不需要这个标记。
    private var focusTransient = false
    // 身份脉冲的「待发」闸：只有重新开始出声的时刻（会话启动、暂停后续播）
    // 才允许打一次，朗读中途的常规 speak 不反复出声。只有 stop 与
    // pauseKeepingFocus 会重新武装；焦点回调不得预支，否则真正出声的那次
    // 反而打不出来（见 AUDIOFOCUS_GAIN）。
    private var pulseArmed = true
    private var pulseTrack: AudioTrack? = null
    private var stallCheck: Runnable? = null
    private var lastTtsEventAt = 0L
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val audio get() = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) interrupt()
        }
    }

    private fun interrupt() {
        val id = utterances.currentId
        stop()
        // Also cancels a Dart play intent while text or engine is loading.
        sink?.success(mapOf("type" to "interrupted", "id" to id, "keepFocus" to false))
    }

    /**
     * 焦点被临时抢走（来电、导航提示）时只停朗读，不清 epoch、不弃焦点：
     * 系统在对方放完时会发 GAIN，我们据此通知 Dart 自动续播。走 [stop]
     * 的话焦点已交还，GAIN 永远不会再来，电话后就永远停在暂停态。
     */
    private fun transientPause() {
        focusTransient = true
        val id = utterances.currentId
        pauseKeepingFocus()
        sink?.success(mapOf("type" to "interrupted", "id" to id, "keepFocus" to true))
    }

    /**
     * 只停引擎、**保留音频焦点**：暂停不是会话终止。走 [stop] 会 abandon
     * 焦点并让焦点回调的代际失效，电话挂断后系统再也不会发 GAIN，自动续播
     * 就永远等不到。临时打断和引擎空闲后的补读走这里。用户手动暂停、永久丢失焦点与
     * 真正结束会话（[shutdown]、切章前的 [stop]）都会弃焦点。
     */
    private fun pauseKeepingFocus() {
        silenceMix()
        // 暂停后再出声就是「重新开始出声」的时刻，脉冲要重新打一次：
        // 停下来这段时间里，「末次出声者」很可能已被别人抢走。
        pulseArmed = true
        cancelStallWatchdog()
        releasePulse()
        utterances.clear()
        try { tts?.stop() } catch (_: Exception) { }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val assets = binding.flutterAssets
        resolveAsset = { assets.getAssetFilePathByName(it) }
        methods = MethodChannel(binding.binaryMessenger, "fqapp/system_tts")
        events = EventChannel(binding.binaryMessenger, "fqapp/system_tts_events")
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
        ContextCompat.registerReceiver(context, noisyReceiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) { sink = eventSink }
    override fun onCancel(arguments: Any?) { sink = null }

    @Suppress("DEPRECATION")
    private fun engines(): List<Map<String, String>> = context.packageManager
        .queryIntentServices(Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE), 0)
        .map { mapOf("package" to it.serviceInfo.packageName, "label" to it.loadLabel(context.packageManager).toString()) }
        .distinctBy { it["package"] }.sortedBy { it["label"] }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "engines" -> result.success(mapOf(
                    "engines" to engines(),
                    "defaultEngine" to Settings.Secure.getString(context.contentResolver, Settings.Secure.TTS_DEFAULT_SYNTH)
                ))
                "voices" -> queryVoices(call, result)
                "preview" -> previewSpeech(call, result)
                "initialize" -> initialize(call, result)
                "narrationMix" -> {
                    val gain = call.argument<Number>("musicVolume")?.toFloat() ?: 0f
                    val effect = call.argument<Number>("effectVolume")?.toFloat() ?: 0f
                    mixRequest = call.argument<String>("request")
                    if (call.argument<Boolean>("http") != true && !focusGranted) {
                        silenceMix()
                    } else if (call.argument<Boolean>("hold") == true) {
                        music.hold()
                        ambience.hold()
                    } else {
                        music.update(context, call.argument("score"), gain, resolveAsset)
                        ambience.update(context, call.argument("effect"), effect, resolveAsset)
                    }
                    result.success(null)
                }
                "deliverySupport" -> result.success(if (shaping) { if (Build.VERSION.SDK_INT >= 24) 2 else 1 } else 0)
                "speak" -> {
                    val text = call.argument<String>("text").orEmpty()
                    val id = call.argument<String>("id").orEmpty()
                    // Queued utterances follow the one playing; the first one of
                    // a new position replaces whatever the engine still holds.
                    val queue = call.argument<Boolean>("queue") == true
                    val retry = call.argument<Boolean>("retryAfterIdle") == true
                    when {
                        !ready -> result.error("not_ready", "朗读引擎尚未就绪", null)
                        text.isBlank() || text.length > TextToSpeech.getMaxSpeechInputLength() || id.isEmpty() ->
                            result.error("invalid_text", "朗读片段为空或过长", null)
                        // An in-flight append or retry cannot reclaim focus after a call
                        // interrupts us. Keep the original listener for AUDIOFOCUS_GAIN.
                        (queue || retry) && !focusGranted ->
                            result.error("tts_interrupted", "朗读已被打断", focusTransient)
                        !requestFocus() -> result.error("audio_focus", "其他应用正在使用音频，请稍后继续", null)
                        else -> {
                            // 重新开始出声的时刻才打身份脉冲（见 pulseArmed）：
                            // 会话启动或暂停后续播各一次，朗读中途不打。
                            if (pulseArmed) {
                                pulseArmed = false
                                playIdentityPulse()
                            }
                            utterances.enqueue(id, append = queue)
                            val mode = if (queue) TextToSpeech.QUEUE_ADD else TextToSpeech.QUEUE_FLUSH
                            val synthesizer = checkNotNull(tts)
                            val gain = if (call.argument<Boolean>("balance") == true) {
                                levels.begin(id, synthesizer.voice?.name.orEmpty())
                            } else 1f
                            val params = Bundle().apply {
                                val volume = call.argument<Number>("roleVolume")?.toFloat() ?: 1f
                                putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, (volume * gain).coerceIn(0f, 1f))
                            }
                            val rate = call.argument<Number>("roleRate")?.toFloat()
                            val pitch = call.argument<Number>("rolePitch")?.toFloat()
                            // Android snapshots the parameters when speak is called. Do not
                            // leave a character's adjustments on the next line or preview.
                            val status = try {
                                if (rate != null) synthesizer.setSpeechRate(rate)
                                if (pitch != null) synthesizer.setPitch(pitch)
                                synthesizer.speak(text, mode, params, id)
                            } finally {
                                if (rate != null) synthesizer.setSpeechRate(speechRate)
                                if (pitch != null) synthesizer.setPitch(speechPitch)
                            }
                            if (status == TextToSpeech.SUCCESS) {
                                lastTtsEventAt = SystemClock.uptimeMillis()
                                armStallWatchdog()
                                result.success(null)
                            } else {
                                stop()
                                result.error("speak_failed", "引擎无法朗读，请检查引擎设置或网络", null)
                            }
                        }
                    }
                }
                "stop" -> { stop(); result.success(null) }
                "setRate" -> {
                    val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.5f, 3f)
                    val accepted = tts?.setSpeechRate(rate) == TextToSpeech.SUCCESS
                    if (accepted) speechRate = rate
                    if (accepted) result.success(null)
                    else result.error("tts_failed", "无法调整朗读语速", null)
                }
                "setPitch" -> {
                    val pitch = (call.argument<Number>("pitch")?.toFloat() ?: 1f).coerceIn(0.5f, 2f)
                    val accepted = tts?.setPitch(pitch) == TextToSpeech.SUCCESS
                    if (accepted) speechPitch = pitch
                    if (accepted) result.success(null)
                    else result.error("tts_failed", "无法调整朗读音调", null)
                }
                "setVoice" -> {
                    val voiceName = call.argument<String>("voice")?.takeIf { it.isNotBlank() }
                    val instance = tts
                    if (instance == null || !ready) {
                        result.error("not_ready", "朗读引擎尚未就绪", null)
                    } else if (applyVoice(instance, voiceName)) {
                        result.success(null)
                    } else {
                        result.error("voice_unavailable", "所选音色不可用", null)
                    }
                }
                // 暂停：停引擎但保住焦点，等 focus_resume 或用户点继续。
                "pause" -> { pauseKeepingFocus(); result.success(null) }
                "shutdown" -> { shutdown(); result.success(null) }
                "settings" -> {
                    try {
                        context.startActivity(Intent("com.android.settings.TTS_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    } catch (_: android.content.ActivityNotFoundException) {
                        context.startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            if (call.method == "initialize") shutdown()
            if (call.method == "narrationMix") silenceMix()
            if (call.method == "speak") stop()
            result.error("tts_failed", "系统朗读不可用，请检查引擎设置后重试", null)
        }
    }

    private fun initialize(call: MethodCall, result: MethodChannel.Result) {
        shutdown()
        val engine = call.argument<String>("engine")?.takeIf { it.isNotBlank() }
        val installed = engines()
        if (installed.isEmpty() || (engine != null && installed.none { it["package"] == engine })) {
            result.error("no_engine", "未找到朗读引擎，请安装或重新选择系统 TTS 引擎", null)
            return
        }
        val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.5f, 3f)
        val pitch = (call.argument<Number>("pitch")?.toFloat() ?: 1f).coerceIn(0.5f, 2f)
        val voiceName = call.argument<String>("voice")?.takeIf { it.isNotBlank() }
        pending = result
        val token = generation
        timeout = Runnable {
            if (token == generation && pending != null) {
                finishInitError("init_timeout", "朗读引擎启动超时，请打开引擎应用检查配置")
            }
        }.also { main.postDelayed(it, 15000) }
        try {
            tts = TextToSpeech(context, { status ->
                // OnInit may be synchronous on a failed bind; defer until tts is assigned.
                main.post {
                    if (token != generation || pending == null) return@post
                    val instance = tts
                    try {
                        if (status != TextToSpeech.SUCCESS || instance == null) {
                            finishInitError("init_failed", "朗读引擎启动失败，请检查引擎配置")
                            return@post
                        }
                        // Do not silently read Chinese with an unrelated fallback language.
                        if (instance.setLanguage(Locale.SIMPLIFIED_CHINESE) < TextToSpeech.LANG_AVAILABLE) {
                            finishInitError("language_missing", "引擎未提供中文语音，请在引擎中配置中文音色")
                            return@post
                        }
                        applyVoice(instance, voiceName)
                        instance.setAudioAttributes(attributes)
                        speechRate = rate
                        speechPitch = pitch
                        val rateOk = instance.setSpeechRate(rate) == TextToSpeech.SUCCESS
                        shaping = instance.setPitch(pitch) == TextToSpeech.SUCCESS && rateOk
                        val meter = SpeechLevelMeter()
                        levels = meter
                        currentEngine = engine
                        instance.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                            override fun onStart(id: String?) = emit(token, id, "start")
                            override fun onBeginSynthesis(id: String?, rate: Int, encoding: Int, channels: Int) =
                                meter.format(id, encoding == AudioFormat.ENCODING_PCM_16BIT)
                            override fun onAudioAvailable(id: String?, audio: ByteArray?) = meter.audio(id, audio)
                            override fun onDone(id: String?) {
                                meter.finish(id)
                                emit(token, id, "done")
                            }
                            @Deprecated("Deprecated in Java")
                            override fun onError(id: String?) = emit(token, id, "error")
                            override fun onError(id: String?, errorCode: Int) = emit(token, id, "error")
                            override fun onStop(id: String?, interrupted: Boolean) =
                                emit(token, id, "engine_stopped")
                            override fun onRangeStart(id: String?, start: Int, end: Int, frame: Int) =
                                emit(token, id, "range", start)
                        })
                        ready = true
                        timeout?.let(main::removeCallbacks)
                        timeout = null
                        val reply = pending
                        pending = null
                        reply?.success(TextToSpeech.getMaxSpeechInputLength())
                    } catch (_: Exception) {
                        finishInitError("init_failed", "朗读引擎配置失败，请检查中文音色")
                    }
                }
            }, engine)
        } catch (_: Exception) {
            finishInitError("init_failed", "朗读引擎启动失败，请检查引擎配置")
        }
    }

    private fun applyVoice(instance: TextToSpeech, voiceName: String?): Boolean {
        return try {
            if (voiceName.isNullOrBlank()) {
                instance.setLanguage(Locale.SIMPLIFIED_CHINESE) >= TextToSpeech.LANG_AVAILABLE
            } else {
                val matched = instance.voices?.firstOrNull { it.name == voiceName } ?: return false
                instance.setVoice(matched) == TextToSpeech.SUCCESS
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun extractVoices(instance: TextToSpeech): List<Map<String, Any>> {
        return try {
            val voices = instance.voices ?: return emptyList()
            voices.map { v ->
                val localeTag = try { v.locale?.toLanguageTag() ?: "" } catch (_: Exception) { "" }
                val displayLocale = try { v.locale?.getDisplayName(Locale.SIMPLIFIED_CHINESE) ?: localeTag } catch (_: Exception) { localeTag }
                mapOf(
                    "name" to v.name,
                    "locale" to localeTag,
                    "label" to if (displayLocale.isNotBlank()) "$displayLocale · ${v.name}" else v.name,
                    "network" to v.isNetworkConnectionRequired,
                    "quality" to v.quality
                )
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun queryVoices(call: MethodCall, result: MethodChannel.Result) {
        val requestedEngine = call.argument<String>("engine")?.takeIf { it.isNotBlank() }
        val active = tts
        if (ready && active != null && (requestedEngine == null || requestedEngine == currentEngine)) {
            result.success(extractVoices(active))
            return
        }
        var replied = false
        var probe: TextToSpeech? = null
        val probeTimeout = Runnable {
            if (!replied) {
                replied = true
                try { probe?.shutdown() } catch (_: Exception) {}
                probe = null
                result.success(emptyList<Map<String, Any>>())
            }
        }
        main.postDelayed(probeTimeout, 8000)
        try {
            probe = TextToSpeech(context, { status ->
                main.post {
                    if (replied) {
                        try { probe?.shutdown() } catch (_: Exception) {}
                        return@post
                    }
                    replied = true
                    main.removeCallbacks(probeTimeout)
                    val list = if (status == TextToSpeech.SUCCESS && probe != null) {
                        extractVoices(probe!!)
                    } else {
                        emptyList()
                    }
                    try { probe?.shutdown() } catch (_: Exception) {}
                    probe = null
                    result.success(list)
                }
            }, requestedEngine)
        } catch (_: Exception) {
            if (!replied) {
                replied = true
                main.removeCallbacks(probeTimeout)
                result.success(emptyList<Map<String, Any>>())
            }
        }
    }

    private fun releasePreviewTts() {
        val old = previewTts
        previewTts = null
        if (old != null) {
            try { old.stop() } catch (_: Exception) {}
            try { old.shutdown() } catch (_: Exception) {}
        }
    }

    private fun previewSpeech(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text")?.takeIf { it.isNotBlank() }
            ?: "这是一段系统朗读试听，当前语速与音调已生效。"
        val requestedEngine = call.argument<String>("engine")?.takeIf { it.isNotBlank() }
        val voiceName = call.argument<String>("voice")?.takeIf { it.isNotBlank() }
        val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.5f, 3f)
        val pitch = (call.argument<Number>("pitch")?.toFloat() ?: 1f).coerceIn(0.5f, 2f)

        releasePreviewTts()
        var replied = false
        var probe: TextToSpeech? = null
        val probeTimeout = Runnable {
            if (!replied) {
                replied = true
                releasePreviewTts()
                result.error("preview_timeout", "试听启动超时，请检查引擎配置", null)
            }
        }
        main.postDelayed(probeTimeout, 10000)
        try {
            probe = TextToSpeech(context, { status ->
                main.post {
                    if (replied) {
                        try { probe?.shutdown() } catch (_: Exception) {}
                        return@post
                    }
                    replied = true
                    main.removeCallbacks(probeTimeout)
                    val instance = probe
                    if (status != TextToSpeech.SUCCESS || instance == null) {
                        releasePreviewTts()
                        result.error("preview_failed", "试听失败，请检查系统 TTS 引擎", null)
                        return@post
                    }
                    try {
                        instance.setLanguage(Locale.SIMPLIFIED_CHINESE)
                        applyVoice(instance, voiceName)
                        instance.setAudioAttributes(attributes)
                        instance.setSpeechRate(rate)
                        instance.setPitch(pitch)
                        instance.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                            override fun onStart(id: String?) {}
                            override fun onDone(id: String?) { main.post { releasePreviewTts() } }
                            @Deprecated("Deprecated in Java")
                            override fun onError(id: String?) { main.post { releasePreviewTts() } }
                            override fun onError(id: String?, errorCode: Int) { main.post { releasePreviewTts() } }
                        })
                        if (instance.speak(text, TextToSpeech.QUEUE_FLUSH, null, "preview-sample") == TextToSpeech.SUCCESS) {
                            main.postDelayed({ if (previewTts === instance) releasePreviewTts() }, 15000)
                            result.success(null)
                        } else {
                            releasePreviewTts()
                            result.error("preview_failed", "引擎无法试听，请检查中文音色", null)
                        }
                    } catch (_: Exception) {
                        releasePreviewTts()
                        result.error("preview_failed", "引擎试听异常", null)
                    }
                }
            }, requestedEngine)
            previewTts = probe
        } catch (_: Exception) {
            if (!replied) {
                replied = true
                main.removeCallbacks(probeTimeout)
                releasePreviewTts()
                result.error("preview_failed", "无法启动试听引擎", null)
            }
        }
    }

    private fun finishInitError(code: String, message: String) {
        val reply = pending
        pending = null
        shutdown()
        reply?.error(code, message, null)
    }

    private fun emit(token: Int, id: String?, type: String, start: Int = 0) {
        main.post {
            if (token != generation || id == null || !utterances.accept(id, type)) return@post
            sink?.success(mapOf("type" to type, "id" to id, "start" to start))
            lastTtsEventAt = SystemClock.uptimeMillis()
            armStallWatchdog()
        }
    }

    private fun armStallWatchdog() {
        cancelStallWatchdog()
        if (utterances.currentId == null) return
        val check = Runnable { checkStall() }
        stallCheck = check
        main.postDelayed(check, TTS_STALL_POLL_MS)
    }

    private fun cancelStallWatchdog() {
        stallCheck?.let(main::removeCallbacks)
        stallCheck = null
    }

    private fun checkStall() {
        stallCheck = null
        val id = utterances.currentId ?: return
        val speaking = try {
            tts?.isSpeaking
        } catch (_: Exception) {
            null
        }
        val idleFor = SystemClock.uptimeMillis() - lastTtsEventAt
        if (speaking == true || idleFor < TTS_STALL_TIMEOUT_MS) {
            val check = Runnable { checkStall() }
            stallCheck = check
            main.postDelayed(check, TTS_STALL_POLL_MS)
            return
        }
        // Unknown engine state is not proof of silence. Only an idle engine
        // with uninterrupted focus may replay the unconfirmed sentence.
        val canRetry = speaking == false && focusGranted && sink != null
        if (canRetry) pauseKeepingFocus() else stop()
        sink?.success(mapOf(
            "type" to "error", "id" to id, "code" to "engine_timeout", "canRetry" to canRetry
        ))
    }

    /**
     * 一次性「身份脉冲」：瞬间输出约 80ms、振幅 3/32767（约 -80dB）的 PCM，
     * 人耳不可闻。adb 实测（dumpsys media_session）：HyperOS 只把 media button
     * session（蓝牙按键路由的目标）判给**真实在输出音频**的应用——系统朗读期间
     * 出声的是 TTS 引擎而非本应用，按键会被丢给其他应用残留的陈旧记录；官方
     * 听书（本应用真实出声）则稳定判给本应用。脉冲借住这条判定：朗读刚启动
     * 时本应用真实出声一瞬，成为「放音者」，蓝牙按键的路由随之落到本应用
     * 会话上。不请求音频焦点，不与 TTS 引擎抢焦点；播完由定时兜底立即
     * 释放，无常驻占用。失败静默跳过——这是机会性增强，不能影响朗读本身。
     */
    private fun playIdentityPulse() {
        releasePulse()
        var track: AudioTrack? = null
        try {
            val sampleRate = 44_100
            val sampleCount = sampleRate * PULSE_DURATION_MS / 1000
            val pcm = ShortArray(sampleCount) { i ->
                (3.0 * sin(2.0 * Math.PI * 440.0 * i / sampleRate)).toInt().toShort()
            }
            val audioTrack = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(pcm.size * 2)
                .build()
            track = audioTrack
            audioTrack.write(pcm, 0, pcm.size)
            pulseTrack = audioTrack
            audioTrack.play()
            main.postDelayed({ releasePulse(audioTrack) }, PULSE_RELEASE_DELAY_MS)
        } catch (_: Throwable) {
            // 静默：脉冲只是给系统的一个「出声信号」，失败不影响朗读。
            track?.let(::releasePulse)
        }
    }

    private fun releasePulse(track: AudioTrack? = pulseTrack) {
        if (track == null) return
        if (pulseTrack === track) pulseTrack = null
        try { track.stop() } catch (_: Exception) { }
        try { track.release() } catch (_: Exception) { }
    }

    @Suppress("DEPRECATION")
    private fun requestFocus(): Boolean {
        if (focusGranted) return true
        // 临时丢失焦点时旧 request 仍在；用户主动恢复必须先弃掉旧 request，
        // 再按当前系统状态重新申请，不能沿用已经失效的监听器。
        releaseFocus()
        val epoch = ++focusEpoch
        val listener = AudioManager.OnAudioFocusChangeListener { change ->
            when (change) {
                AudioManager.AUDIOFOCUS_GAIN ->
                    main.post {
                        if (epoch != focusEpoch || !focusTransient) return@post
                        focusGranted = true
                        focusTransient = false
                        // 只通知 Dart 续播，这里不打身份脉冲：通话走 Telecom，
                        // 不参与 media button 派发，夺不走按键归属（真机上
                        // 「挂断后没脉冲按键照常有效」已经证实）。而在这个
                        // 分支里预支 pulseArmed，会吃掉紧接着那次 speak 的
                        // 脉冲配额——把唯一的保障提前用掉。
                        sink?.success(mapOf("type" to "focus_resume"))
                    }
                AudioManager.AUDIOFOCUS_LOSS ->
                    main.post {
                        if (epoch != focusEpoch) return@post
                        focusGranted = false
                        focusTransient = false
                        interrupt()
                    }
                else ->
                    main.post {
                        if (epoch != focusEpoch) return@post
                        focusGranted = false
                        transientPause()
                    }
            }
        }
        val status = if (Build.VERSION.SDK_INT >= 26) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes).setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(listener, main).build().also { focusRequest = it }
            audio.requestAudioFocus(request)
        } else {
            audio.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        if (status == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            focusListener = listener
            focusGranted = true
            return true
        }
        releaseFocus()
        return false
    }

    @Suppress("DEPRECATION")
    private fun stop() {
        silenceMix()
        focusEpoch++
        // 全停即一次会话终止：下次重新开播时脉冲要重新打一次（资格可能
        // 已被其他出声者抢走），临时焦点标记也一并复位。
        focusTransient = false
        focusGranted = false
        pulseArmed = true
        cancelStallWatchdog()
        releasePulse()
        utterances.clear()
        try { tts?.stop() } catch (_: Exception) { }
        releaseFocus()
    }

    @Suppress("DEPRECATION")
    private fun releaseFocus() {
        val request = focusRequest
        val listener = focusListener
        focusRequest = null
        focusListener = null
        focusGranted = false
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                request?.let { audio.abandonAudioFocusRequest(it) }
            } else {
                listener?.let { audio.abandonAudioFocus(it) }
            }
        } catch (_: Exception) { }
    }

    private fun shutdown() {
        generation++
        timeout?.let(main::removeCallbacks)
        timeout = null
        val reply = pending
        pending = null
        reply?.error("cancelled", "已取消启动朗读", null)
        stop()
        ready = false
        currentEngine = null
        releasePreviewTts()
        try { tts?.shutdown() } catch (_: Exception) { }
        tts = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        shutdown()
        context.unregisterReceiver(noisyReceiver)
        sink = null
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }
}
