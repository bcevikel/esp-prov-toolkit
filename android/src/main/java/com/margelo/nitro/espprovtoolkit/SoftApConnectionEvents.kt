package com.margelo.nitro.espprovtoolkit

import android.util.Log
import com.espressif.provisioning.DeviceConnectionEvent
import com.espressif.provisioning.ESPConstants
import com.espressif.provisioning.ESPDevice
import java.lang.reflect.Field

/**
 * Tells whether a SoftAP connection event belongs to a device.
 *
 * The SDK posts its connection events on one bus for all devices, with no device in them. A
 * cancelled attempt's late "connection failed" (up to about 15 s later: three tries, each with
 * a 5 s connect timeout) would then end the next attempt, on another device. But the SDK sets
 * the posting device's state right before it posts:
 * - "connected" comes after the device answered its version request, so its version info is set;
 * - "connection failed" comes after the device's third failed try, so its try counter is 3.
 *
 * The version info is public; clearing it and the try counter are private fields of SDK 2.2.3,
 * read by reflection. If they can't be read, every event counts, as before.
 *
 * The 3 is a literal in the SDK, not a field this can read. If a later SDK tried fewer times,
 * its own "connection failed" would be ignored and the connect would never end; see
 * [stoppedTrying] for the fallback.
 */
object SoftApConnectionEvents {
  private const val TAG = "EspProvToolkit"
  // ESPDevice gives up after this many tries of its version request.
  private const val SDK_TRIES = 3

  private val triesField: Field? = privateField("deviceConnectionReqCount")
  private val versionInfoField: Field? = privateField("versionInfo")

  private fun privateField(name: String): Field? =
    runCatching { ESPDevice::class.java.getDeclaredField(name).apply { isAccessible = true } }
      .onFailure { Log.w(TAG, "ESPDevice.$name not readable; connection events can't be told apart") }
      .getOrNull()

  /** Before connectWiFiDevice(): forget the version info of an earlier connect of this device. */
  fun prepare(device: ESPDevice) {
    runCatching { versionInfoField?.set(device, null) }
  }

  /** The device's try counter, or null when it can't be read. */
  fun tries(device: ESPDevice): Int? =
    triesField?.let { field -> runCatching { field.getInt(device) }.getOrNull() }

  fun isFor(device: ESPDevice, event: DeviceConnectionEvent): Boolean =
    when (event.eventType) {
      ESPConstants.EVENT_DEVICE_CONNECTED -> device.versionInfo != null
      ESPConstants.EVENT_DEVICE_CONNECTION_FAILED -> {
        val tries = tries(device)
        tries == null || tries >= SDK_TRIES
      }
      else -> true
    }

  /**
   * How long after an ignored "connection failed" to look again. One SDK 2.2.3 try takes at most
   * a 5 s connect timeout plus a 100 ms pause, so a device still trying has counted on by then.
   */
  const val RECHECK_MS = 10_000L

  /**
   * The fallback for an ignored "connection failed": [RECHECK_MS] later, a try counter that has
   * not moved since means the device stopped trying, so that event was its own last failure
   * (an SDK that tries fewer than 3 times). With SDK 2.2.3 the device counts on, or its own
   * failure at 3 has ended the connect already, so nothing changes there.
   *
   * Known limit: a try that has connected but waits more than [RECHECK_MS] for the device's
   * answer (the SDK sets no read timeout) doesn't move the counter either, so another device's
   * late failure arriving then fails this healthy connect. It needs both at once; left as is.
   */
  fun stoppedTrying(device: ESPDevice, triesAtEvent: Int?): Boolean =
    triesAtEvent != null && tries(device) == triesAtEvent
}
