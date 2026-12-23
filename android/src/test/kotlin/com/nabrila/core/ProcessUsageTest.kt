package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProcessUsageTest {
  @Test
  fun thePagesInMemoryAreTheSecondNumberOfStatm() {
    assertEquals(8021L, ProcessUsage.residentPages("29184 8021 5120 1 0 9000 0\n"))
  }

  @Test
  fun whatIsNotAStatmSaysNothing() {
    assertNull(ProcessUsage.residentPages(""))
    assertNull(ProcessUsage.residentPages("29184"))
    assertNull(ProcessUsage.residentPages("29184 many"))
  }
}
