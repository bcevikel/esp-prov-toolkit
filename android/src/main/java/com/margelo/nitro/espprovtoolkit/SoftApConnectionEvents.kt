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

  fun isFor(device: ESPDevice, event: DeviceConnectionEvent): Boolean =
    when (event.eventType) {
      ESPConstants.EVENT_DEVICE_CONNECTED -> device.versionInfo != null
      ESPConstants.EVENT_DEVICE_CONNECTION_FAILED -> {
        val tries = triesField?.let { field -> runCatching { field.getInt(device) }.getOrNull() }
        tries == null || tries >= SDK_TRIES
      }
      else -> true
    }
}
