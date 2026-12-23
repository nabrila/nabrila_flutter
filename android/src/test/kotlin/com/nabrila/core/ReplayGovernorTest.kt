package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the rule is for. Its numbers are in the shared vectors (`parity.json`), one set for all languages. */
class ReplayGovernorTest {
  /** Feeds [count] captures that take what [cost] says for the size in use; gives the sizes they were taken at. */
  private fun ReplayGovernor.run(count: Int, cost: (Double) -> Double): List<Double> = List(count) {
    val scale = mode(Signals()).scale
    captured(cost(scale))
    scale
  }

  @Test
  fun slowCapturesStepDownAndSaySoAndFastOnesStepBackUp() {
    val governor = ReplayGovernor().apply { begin(PhoneClass.HIGH) }
    governor.run(12) { 85.0 }
    assertEquals(
      ReplayMode(2.0 / 3, 4000, paused = false, videoAllowed = true, why = PaceReason.SLOW, tookMs = 85),
      governor.mode(Signals()),
    )
    governor.run(20) { 5.0 }
    assertEquals(ReplayMode(1.0, 1000, paused = false, videoAllowed = true), governor.mode(Signals()))
  }

  @Test
  fun aSizeThePhoneCannotHoldIsTriedLessAndLess() {
    // Fast at 1x, slow at 1.5x: going up and down all day would cost it three slow captures in every five.
    val sizes = ReplayGovernor().run(600) { scale -> if (scale == 1.0) 60.0 else 12.0 }
    assertTrue(sizes.count { it == 1.0 } in 1..60)
  }

  @Test
  fun theNextRunBeginsWhereThisOneWasAndABadDayIsNotForEver() {
    val slow = ReplayGovernor().apply { begin(PhoneClass.HIGH) }
    assertNull(slow.pace)
    slow.run(40) { 60.0 }
    val next = ReplayGovernor().apply { begin(PhoneClass.HIGH, slow.pace) }
    assertEquals(2000, next.mode(Signals()).intervalMs)
    assertEquals(PaceReason.SLOW, next.mode(Signals()).why)
    next.run(12) { 9.0 }
    assertEquals(1.0, next.mode(Signals()).scale, 0.0)
  }

  @Test
  fun onceThereAreCapturesTheyKnowBetterThanTheMemory() {
    val governor = ReplayGovernor()
    governor.run(6) { 9.0 }
    governor.begin(PhoneClass.LOW, Pace(3, 4))
    assertEquals(1.0, governor.mode(Signals()).scale, 0.0)
  }
}
