package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Test

class PhoneClassTest {
  private val gib = 1L shl 30

  private fun of(memoryGib: Double?, lowRam: Boolean = false, performance: Int = 0) =
    PhoneClass.of(lowRam, memoryGib?.let { (it * gib).toLong() }, performance)

  @Test fun whatTheMakerDeclaresComesFirst() {
    assertEquals(PhoneClass.HIGH, of(7.2, performance = 33))
    assertEquals(PhoneClass.HIGH, of(null, performance = 30))
    assertEquals(PhoneClass.NORMAL, of(5.4, performance = 20))
    assertEquals(PhoneClass.LOW, of(3.6, performance = 10))
    assertEquals(PhoneClass.LOW, of(1.8, performance = 1))
  }

  @Test fun aPhoneThatDeclaresNothingGoesByItsMemory() {
    assertEquals(PhoneClass.LOW, of(1.8))
    assertEquals(PhoneClass.LOW, of(2.8))
    assertEquals(PhoneClass.NORMAL, of(3.6))
    assertEquals(PhoneClass.NORMAL, of(11.2))
    assertEquals(PhoneClass.LOW, of(3.6, lowRam = true))
  }

  @Test fun nothingKnownIsANormalPhone() {
    assertEquals(PhoneClass.NORMAL, of(null))
    assertEquals(PhoneClass.NORMAL, of(0.0))
  }
}
