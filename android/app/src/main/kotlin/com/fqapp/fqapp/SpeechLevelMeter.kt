package com.fqapp.fqapp

import kotlin.math.sqrt

/** Learns a conservative attenuation per voice from synthesized PCM, never microphone input. */
internal class SpeechLevelMeter {
    private val gains = mutableMapOf<String, Float>()
    private var utterance: String? = null
    private var voice = ""
    private var sum = 0.0
    private var samples = 0
    private var pcm16 = false

    @Synchronized fun begin(id: String, name: String): Float {
        utterance = id
        voice = name
        sum = 0.0
        samples = 0
        pcm16 = false
        return gains[name] ?: 1f
    }

    @Synchronized fun format(id: String?, supported: Boolean) {
        if (id == utterance) pcm16 = supported
    }

    @Synchronized fun audio(id: String?, data: ByteArray?) {
        if (utterance == null || id != utterance || !pcm16 || data == null) return
        for (i in 1 until data.size step 2) {
            val value = ((data[i].toInt() shl 8) or (data[i - 1].toInt() and 255)) / 32768.0
            if (kotlin.math.abs(value) < .005) continue
            sum += value * value
            samples++
        }
    }

    @Synchronized fun finish(id: String?) {
        if (id == null || utterance != id) return
        utterance = null
        if (samples < 1600) return
        val target = (.12 / sqrt(sum / samples)).toFloat().coerceIn(.35f, 1f)
        gains[voice] = gains[voice]?.let { it * .6f + target * .4f } ?: target
    }
}
