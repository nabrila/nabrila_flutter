package com.nabrila.core

import android.os.Build

/** The version of Android as the owner of the phone knows it, and the API level a developer asks for. */
object SystemVersion {
  /** "Android 14 (API 34)": what the report and the viewer show for the system. */
  fun of(release: String?, sdk: Int): String =
    "Android ${release.orEmpty().ifEmpty { "?" }} (API $sdk)"

  fun read(): String = of(Build.VERSION.RELEASE, Build.VERSION.SDK_INT)
}
