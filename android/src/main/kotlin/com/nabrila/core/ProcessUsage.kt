package com.nabrila.core

import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import java.io.File

/** What the app has used of the phone since it started. Null is what the system does not say. */
data class Usage(
  /** Processor time, all its threads together. */
  val cpuMicros: Long? = null,
  /** Memory of the app that is in the phone's memory now. */
  val memoryBytes: Long? = null,
  /** How long ago the process started, without the time the phone slept. */
  val ageMicros: Long? = null,
)

/** Reads [Usage] from the system. Every read is best effort. */
object ProcessUsage {
  fun read(): Usage = Usage(
    cpuMicros = runCatching { Process.getElapsedCpuTime() * 1000 }.getOrNull(),
    memoryBytes = runCatching {
      residentPages(File("/proc/self/statm").readText())?.times(Os.sysconf(OsConstants._SC_PAGESIZE))
    }.getOrNull(),
    ageMicros = runCatching { age() }.getOrNull(),
  )

  /** The second number of `/proc/self/statm`: pages of the process that are in memory. */
  internal fun residentPages(statm: String): Long? = statm.trim().split(' ').getOrNull(1)?.toLongOrNull()

  private fun age(): Long? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return null
    return (SystemClock.uptimeMillis() - Process.getStartUptimeMillis()) * 1000
  }
}
