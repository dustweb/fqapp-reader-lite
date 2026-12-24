package com.fqapp.fqapp

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.EventChannel

/** Active only while the foreground timer subscribes to shake extensions. */
internal class SleepShake(context: Context) : SensorEventListener, EventChannel.StreamHandler {
    private val manager = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    private var sink: EventChannel.EventSink? = null
    private var peak = 0L
    private var lastTrigger = 0L
    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        val sensor = manager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        if (sensor == null || manager?.registerListener(this, sensor, SensorManager.SENSOR_DELAY_GAME) != true) {
            events.error("unavailable", "没有可用的加速度传感器", null)
            events.endOfStream()
            return
        }
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        manager?.unregisterListener(this)
        sink = null
        peak = 0L
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onSensorChanged(event: SensorEvent) {
        val now = event.timestamp / 1_000_000L
        val (x, y, z) = event.values
        if (x*x + y*y + z*z < 625f || now - lastTrigger < 4000L) return
        if (peak != 0L && now - peak in 140L..850L) {
            peak = 0L
            lastTrigger = now
            sink?.success(true)
        } else if (peak == 0L || now - peak > 850L) {
            peak = now
        }
    }
}
