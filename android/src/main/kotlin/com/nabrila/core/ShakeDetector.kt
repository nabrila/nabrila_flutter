package com.nabrila.core

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import kotlin.math.sqrt

/**
 * Tells its owner when the phone is shaken, through [onShake]. It reads the
 * accelerometer, which needs no permission, and only between [start] and
 * [stop] (the app is in the foreground): no sensor runs in the background.
 * What counts as a shake is [ShakeRule]. It knows nothing about the SDK that
 * listens: each one adapts [onShake] to its own channel.
 */
internal class ShakeDetector(context: Context, private val onShake: () -> Unit) : SensorEventListener {
  private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
  private val rule = ShakeRule()
  private var running = false

  /** False when the phone has no accelerometer; nothing is listened to then. */
  fun start(): Boolean {
    val accelerometer = sensors?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return false
    if (running) return true
    running = sensors.registerListener(this, accelerometer, SensorManager.SENSOR_DELAY_GAME)
    return running
  }

  fun stop() {
    sensors?.unregisterListener(this)
    running = false
    rule.reset()
  }

  override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

  override fun onSensorChanged(event: SensorEvent) {
    val x = event.values[0]
    val y = event.values[1]
    val z = event.values[2]
    if (rule.isShake(event.timestamp / 1_000_000, sqrt(x * x + y * y + z * z))) onShake()
  }
}
