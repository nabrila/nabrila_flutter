package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReplayGovernorTest {
  @Test
  fun aFinePhoneRecordsAtFullSizeEverySecond() {
    val mode = ReplayGovernor().mode(Signals())
    assertEquals(ReplayMode(1.0, 1000, paused = false, videoAllowed = true), mode)
  }

  @Test
  fun slowCapturesStepDownAndFastOnesStepBackUp() {
    val governor = ReplayGovernor()
    repeat(3) { governor.captured(80) }
    assertEquals(0.5, governor.mode(Signals()).scale, 0.0)
    assertEquals(2000, governor.mode(Signals()).intervalMs)
    repeat(20) { governor.captured(5) }
    assertEquals(1.0, governor.mode(Signals()).scale, 0.0)
  }

  @Test
  fun batterySaverOrAHotPhoneHalvesSizeAndRate() {
    val governor = ReplayGovernor()
    assertEquals(ReplayMode(0.5, 2000, false, true), governor.mode(Signals(powerSave = true)))
    assertEquals(ReplayMode(0.5, 2000, false, true), governor.mode(Signals(thermal = 2)))
  }

  @Test
  fun lowMemoryOrCriticalHeatPauses() {
    val governor = ReplayGovernor()
    assertTrue(governor.mode(Signals(lowMemory = true)).paused)
    assertTrue(governor.mode(Signals(thermal = 3)).paused)
  }

  @Test
  fun littleFreeDiskDropsTheVideoOnly() {
    val mode = ReplayGovernor().mode(Signals(freeDiskBytes = 50L * 1024 * 1024))
    assertFalse(mode.videoAllowed)
    assertFalse(mode.paused)
    assertTrue(ReplayGovernor().mode(Signals(freeDiskBytes = null)).videoAllowed)
  }
}
