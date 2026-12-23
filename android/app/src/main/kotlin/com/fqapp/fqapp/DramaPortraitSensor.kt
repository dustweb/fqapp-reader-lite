package com.fqapp.fqapp

import android.app.Activity
import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
import android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
import android.content.res.Configuration
import android.os.Handler
import android.view.OrientationEventListener
import android.view.Surface
import kotlin.math.abs

// SENSOR_PORTRAIT can reject 180° on phones with config_allowAllRotations=false.
// Accept only the two upright cones and require a stable position before switching.
internal class PortraitFlip(
    private val uprightDegrees: Int,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val apply: (Int) -> Unit,
) : Runnable {
    private var pending: Int? = null

    fun sample(degrees: Int) {
        val distance = abs(degrees - uprightDegrees)
        val next = when {
            degrees !in 0..359 -> null
            distance <= 35 || distance >= 325 -> SCREEN_ORIENTATION_PORTRAIT
            abs(distance - 180) <= 35 -> SCREEN_ORIENTATION_REVERSE_PORTRAIT
            else -> null
        }
        if (next == pending) return
        reset()
        pending = next
        if (next != null) schedule(this, 200L)
    }

    override fun run() {
        pending?.let(apply)
    }

    fun reset() {
        cancel(this)
        pending = null
    }
}

internal class DramaPortraitSensor(private val activity: Activity, private val handler: Handler) {
    // OrientationEventListener reports clockwise degrees from the natural
    // device position, the opposite sign to Display.rotation.
    @Suppress("DEPRECATION")
    private val rotation = activity.windowManager.defaultDisplay.rotation
    private val landscape = activity.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
    private val naturalLandscape = landscape != (rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270)
    private val uprightDegrees = if (naturalLandscape) 90 else 0
    val inverted = rotation == if (naturalLandscape) Surface.ROTATION_90 else Surface.ROTATION_180

    fun watch(apply: (Int) -> Unit): () -> Unit {
        val flip = PortraitFlip(
            uprightDegrees,
            { task, delay -> handler.postDelayed(task, delay) },
            { task -> handler.removeCallbacks(task) },
            apply,
        )
        val sensor = object : OrientationEventListener(activity) {
            override fun onOrientationChanged(orientation: Int) = flip.sample(orientation)
        }
        if (sensor.canDetectOrientation()) sensor.enable()
        return {
            sensor.disable()
            flip.reset()
        }
    }
}
