package com.nabrila.core

import android.app.ActivityManager
import android.content.Context
import android.os.Build

/**
 * How strong a phone is, as Android tells it. It says where the replay begins and gives a report
 * some context; how long the captures take decides everything after that.
 */
enum class PhoneClass {
  LOW,
  NORMAL,
  HIGH,
  ;

  companion object {
    /**
     * What Android asks of its performance class 10, in memory the apps can reach. A phone sold
     * with 3 GB has less and one sold with 4 GB has more.
     */
    private const val ENOUGH_MEMORY = 3_274_912_563L // 3.05 GiB

    /**
     * [performance] is the class the maker declares: from 30 on for the strong phones it was made
     * for, 1, 10 and 20 for the ones below them (since Android 17), and 0 when it says nothing,
     * which is what most phones do. Those are told apart by [memoryBytes], null when unknown.
     */
    fun of(lowRam: Boolean, memoryBytes: Long?, performance: Int): PhoneClass = when {
      performance >= 30 -> HIGH
      performance >= 20 -> NORMAL
      performance > 0 || lowRam -> LOW
      memoryBytes != null && memoryBytes in 1 until ENOUGH_MEMORY -> LOW
      else -> NORMAL
    }

    /** Best effort: what the system does not say counts as a normal phone. */
    fun read(context: Context): PhoneClass = runCatching {
      val activity = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
      val memory = ActivityManager.MemoryInfo().also { activity?.getMemoryInfo(it) }
      of(
        lowRam = activity?.isLowRamDevice == true,
        memoryBytes = memory.totalMem,
        performance = if (Build.VERSION.SDK_INT >= 31) Build.VERSION.MEDIA_PERFORMANCE_CLASS else 0,
      )
    }.getOrDefault(NORMAL)
  }
}
