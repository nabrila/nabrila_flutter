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
 *
 * Every reading wakes the main thread of the app, and almost none is a shake:
 * a phone at rest is read ten times a second. The first strong reading brings
 * in a second listener that reads fifty, and it leaves when nothing moved for
 * a second. The calm one stays on meanwhile, so the sensor is never turned
 * off and on again, which takes some phones hundreds of milliseconds.
 */
internal class ShakeDetector(context: Context, private val onShake: () -> Unit) {
  private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
  private val rule = ShakeRule()
  private val calm = Reader()
  private val close = Reader()

  /** Whose readings count: the calm one until the first of the close one. */
  private var heard = calm
  private var running = false
  private var looking = false

  /** False when the phone has no accelerometer; nothing is listened to then. */
  fun start(): Boolean {
    if (!running) running = listen(calm, ShakeRule.CALM_EVERY_MS)
    return running
  }

  fun stop() {
    lookAway()
    sensors?.unregisterListener(calm)
    running = false
    rule.reset()
  }

  private fun listen(reader: Reader, everyMs: Long): Boolean {
    val accelerometer = sensors?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return false
    return sensors.registerListener(reader, accelerometer, (everyMs * 1000).toInt())
  }

  private fun lookAway() {
    if (looking) sensors?.unregisterListener(close)
    looking = false
    heard = calm
  }

  private fun read(reader: Reader, event: SensorEvent) {
    if (reader === close) heard = close
    if (reader !== heard) return
    val (x, y, z) = event.values
    val nowMs = event.timestamp / 1_000_000
    if (rule.isShake(nowMs, sqrt(x * x + y * y + z * z))) onShake()
    val stirred = rule.stirred(nowMs)
    if (stirred && !looking) looking = listen(close, ShakeRule.CLOSE_EVERY_MS)
    if (!stirred && looking) lookAway()
  }

  private inner class Reader : SensorEventListener {
    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onSensorChanged(event: SensorEvent) = read(this, event)
  }
}
