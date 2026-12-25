package com.nabrila.core

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.os.StatFs

/** Reads [Signals] from the system. Every read is best effort: a failure answers "fine". */
class DeviceSignals(context: Context) {
  private val app = context.applicationContext
  private val activity = app.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
  private val power = app.getSystemService(Context.POWER_SERVICE) as? PowerManager

  fun read(): Signals = readVitals().copy(freeDiskBytes = freeDiskBytes())

  internal fun readVitals(): Signals = Signals(
    lowMemory = runCatching {
      val info = ActivityManager.MemoryInfo()
      activity?.getMemoryInfo(info)
      info.lowMemory
    }.getOrDefault(false),
    powerSave = runCatching { power?.isPowerSaveMode == true }.getOrDefault(false),
    thermal = runCatching { thermal() }.getOrDefault(0),
  )

  fun freeDiskBytes(): Long? = runCatching { StatFs(app.filesDir.path).availableBytes }.getOrNull()

  private fun thermal(): Int {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
    return when (power?.currentThermalStatus ?: PowerManager.THERMAL_STATUS_NONE) {
      PowerManager.THERMAL_STATUS_NONE, PowerManager.THERMAL_STATUS_LIGHT -> 0
      PowerManager.THERMAL_STATUS_MODERATE -> 1
      PowerManager.THERMAL_STATUS_SEVERE -> 2
      else -> 3
    }
  }
}
