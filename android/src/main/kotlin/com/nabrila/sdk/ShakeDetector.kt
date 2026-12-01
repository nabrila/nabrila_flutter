package com.nabrila.sdk

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.EventChannel
import kotlin.math.sqrt

/**
 * Tells Dart when the phone is shaken. It reads the accelerometer, which
 * needs no permission, and only while Dart listens (the app is in the
 * foreground): no sensor runs in the background. What counts as a shake is [ShakeRule].
 */
internal class ShakeDetector(context: Context) : EventChannel.StreamHandler, SensorEventListener {
  private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
  private var sink: EventChannel.EventSink? = null
  private val rule = ShakeRule()

  override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
    val accelerometer = sensors?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    if (accelerometer == null) {
      events.endOfStream()
      return
    }
    sink = events
    sensors.registerListener(this, accelerometer, SensorManager.SENSOR_DELAY_GAME)
  }

  override fun onCancel(arguments: Any?) {
    sensors?.unregisterListener(this)
    sink = null
    rule.reset()
  }

  override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

  override fun onSensorChanged(event: SensorEvent) {
    val x = event.values[0]
    val y = event.values[1]
    val z = event.values[2]
    if (rule.isShake(event.timestamp / 1_000_000, sqrt(x * x + y * y + z * z))) sink?.success(null)
  }
}
