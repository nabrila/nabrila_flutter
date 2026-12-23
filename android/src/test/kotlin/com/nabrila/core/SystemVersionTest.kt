package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Test

class SystemVersionTest {
  @Test
  fun readsAsTheViewerShowsIt() {
    assertEquals("Android 14 (API 34)", SystemVersion.of("14", 34))
    assertEquals("Android ? (API 24)", SystemVersion.of(null, 24))
  }
}
