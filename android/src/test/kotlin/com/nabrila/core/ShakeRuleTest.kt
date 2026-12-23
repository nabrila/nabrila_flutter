package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ShakeRuleTest {
  /** Readings every 20 ms from [startMs] to [endMs]; how many shakes fired. */
  private fun ShakeRule.feed(startMs: Long, endMs: Long, magnitude: (Long) -> Float): Int {
    var shakes = 0
    var t = startMs
    while (t <= endMs) {
      if (isShake(t, magnitude(t))) shakes++
      t += 20
    }
    return shakes
  }

  @Test
  fun aRealShakeFiresOnce() {
    val rule = ShakeRule()
    assertEquals(1, rule.feed(10_000, 10_600) { 20f })
  }

  @Test
  fun aShakeKeptUpFiresAgainOnlyAfterTheCooldown() {
    val rule = ShakeRule()
    // 10.0 s → 12.0 s of shaking: one at ~10.25 s, the next after 1.5 s.
    assertEquals(2, rule.feed(10_000, 12_000) { 20f })
  }

  @Test
  fun walkingIsNotAShake() {
    val rule = ShakeRule()
    // Steps: every other reading above the threshold, half of them at most.
    assertEquals(0, rule.feed(10_000, 13_000) { t -> if ((t / 20) % 2 == 0L) 15f else 9.8f })
  }

  @Test
  fun aSingleBumpIsNotAShake() {
    val rule = ShakeRule()
    assertEquals(0, rule.feed(10_000, 11_000) { t -> if (t < 10_100) 30f else 9.8f })
  }

  @Test
  fun tooFewReadingsAreNotAShake() {
    val rule = ShakeRule()
    assertFalse(rule.isShake(10_000, 30f))
    assertFalse(rule.isShake(10_300, 30f))
    assertFalse(rule.isShake(10_400, 30f))
  }

  @Test
  fun resetForgetsHalfAShake() {
    val rule = ShakeRule()
    assertEquals(0, rule.feed(10_000, 10_200) { 20f })
    rule.reset()
    // Without the reset, the next 60 ms would complete the shake.
    assertEquals(0, rule.feed(10_220, 10_280) { 20f })
  }

  @Test
  fun earlyBootShakeFiresBeforeCooldownElapsed() {
    val rule = ShakeRule()
    assertEquals(1, rule.feed(100, 600) { 20f })
  }

  @Test
  fun recoversFromBackwardsClockJump() {
    val rule = ShakeRule()
    assertEquals(1, rule.feed(10_000, 10_500) { 20f })
    assertEquals(1, rule.feed(2_000, 2_500) { 20f })
  }

  @Test
  fun aShakeIsFoundWhenTheReadingsStartSlowly() {
    val rule = ShakeRule()
    for (t in 9_000L..10_000L step 100) assertFalse(rule.isShake(t, 9.8f))
    // The slow reading that found it, then one every 20 ms.
    assertFalse(rule.isShake(10_100, 20f))
    assertEquals(1, rule.feed(10_140, 10_600) { 20f })
  }

  @Test
  fun aBumpIsNotAShakeEither_afterSlowReadings() {
    val rule = ShakeRule()
    for (t in 9_000L..10_000L step 100) assertFalse(rule.isShake(t, 9.8f))
    assertFalse(rule.isShake(10_100, 40f))
    assertEquals(0, rule.feed(10_140, 11_400) { t -> if (t < 10_220) 40f else 9.8f })
  }

  @Test
  fun aGapWithoutReadingsIsNotAShake() {
    val rule = ShakeRule()
    assertFalse(rule.isShake(10_000, 9.8f))
    assertFalse(rule.isShake(10_400, 30f))
    assertFalse(rule.isShake(10_420, 30f))
    assertFalse(rule.isShake(10_440, 30f))
  }

  @Test
  fun itIsStirredForASecondAfterAStrongReading() {
    val rule = ShakeRule()
    rule.isShake(10_000, 9.8f)
    assertFalse(rule.stirred(10_000))
    rule.isShake(10_100, 14f)
    rule.isShake(11_100, 9.8f)
    assertTrue(rule.stirred(11_100))
    rule.isShake(11_120, 9.8f)
    assertFalse(rule.stirred(11_120))
    rule.isShake(11_140, 14f)
    rule.reset()
    assertFalse(rule.stirred(11_140))
  }
}
