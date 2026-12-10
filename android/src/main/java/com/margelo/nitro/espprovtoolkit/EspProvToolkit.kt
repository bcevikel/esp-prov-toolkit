package com.margelo.nitro.espprovtoolkit

import android.Manifest
import android.bluetooth.BluetoothDevice
import android.content.Context
import android.net.wifi.WifiManager
import android.util.Log
import androidx.annotation.RequiresPermission
import com.espressif.provisioning.ESPConstants
import com.espressif.provisioning.ESPDevice
import com.facebook.proguard.annotations.DoNotStrip
import com.facebook.react.bridge.ReactApplicationContext
import com.margelo.nitro.core.Promise
import com.margelo.nitro.espprovtoolkit.Wrappers
import android.util.Base64
import java.util.Collections
import java.util.WeakHashMap
import java.util.concurrent.ConcurrentHashMap

@DoNotStrip
class EspProvToolkit : HybridEspProvToolkitSpec() {
  companion object{
    const val TAG = "EspProvToolkit"
    // Written and read from different threads.
    val devices : MutableMap<String,ESPDevice> = ConcurrentHashMap()
    // Devices whose session opened and was not closed since: the SDK has no such check.
    private val openSessions: MutableSet<ESPDevice> =
      Collections.synchronizedSet(Collections.newSetFromMap(WeakHashMap()))
    // How many times each device was disconnected. A connect notes it when it starts: if it
    // changed by the time the connect ends, a disconnect came in between and wins.
    private val disconnects: MutableMap<ESPDevice, Int> = Collections.synchronizedMap(WeakHashMap())

    private fun disconnectCount(device: ESPDevice): Int = disconnects[device] ?: 0

    private fun noteDisconnect(device: ESPDevice) {
      synchronized(disconnects) {
        disconnects[device] = disconnectCount(device) + 1
        openSessions.remove(device)
      }
    }

    /** Marks the session open unless a disconnect came in since [count]; one step. */
    private fun openUnlessDisconnected(device: ESPDevice, count: Int): Boolean =
      synchronized(disconnects) {
        if (disconnectCount(device) != count) return@synchronized false
        openSessions.add(device)
        true
      }
  }

  private var locationHelper: LocationPermissionHelper? = null

  private fun storeDevice(device: ESPDevice, key: String){
    val old = devices.put(key, device)
    // A replaced device can't be disconnected from JS any more: release its network callback.
    if (old != null && old !== device) {
      Wrappers.releaseSdkWifiCallback(old)
    }
  }

  private fun getDevice(deviceName: String): ESPDevice{
    return devices[deviceName] ?: throw PTException(PTExtendedError.RUNTIME_DOES_NOT_EXIST_LOCALLY)
  }

  private fun getLocationHelper() : LocationPermissionHelper{
    val ctx = Wrappers.getContext()
      ?: throw IllegalStateException("Wrapper's ReactContext cannot be null.")

    val existing = locationHelper
    if (existing == null || existing.context != ctx) {
      val newHelper = LocationPermissionHelper(ctx)
      locationHelper = newHelper
      return newHelper
    }
    return existing
  }

  private fun getContext(): ReactApplicationContext{
    return Wrappers.getContext() ?: throw IllegalStateException("Wrapper's ReactContext cannot be null");
  }

  private fun handleExceptions(e: Exception): PTExtendedError{
    return when (e) {
        is PTException -> PTExtendedError.fromCodeOrDefault(e.getCode())
      is SecurityException -> PTExtendedError.ESP_INSUFFICIENT_PERMISSIONS
      else -> {
        // Try to get code from known list of messages
        val errorCode = e.message?.let { PTExtendedError.fromDescription(it) }
        errorCode?.let { return  errorCode }
        // An error the toolkit doesn't know: give it a code, instead of rethrowing it without one.
        Log.e(TAG,"Unknown native error: $e")
        PTExtendedError.ESP_NATIVE_UNKNOWN_ERROR
      }
    }
  }

  @RequiresPermission(allOf = [Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.BLUETOOTH_ADMIN, Manifest.permission.BLUETOOTH])
  override fun searchForESPDevices(
    devicePrefix: String,
    transport: PTTransport,
    security: PTSecurity
  ): Promise<PTSearchResult> {
    return Promise.async {
      val ctx = getContext()
      var deviceNameList : MutableList<String> = mutableListOf()
      try {
        if(transport == PTTransport.TRANSPORT_BLE){
          // Get permissions for BLE scanning
          PermissionsHelper.requestBleScanPerms(ctx)
          // Perform the scan
          val espBleMetadata = Wrappers.searchBle(devicePrefix)
          // construct the devices and add them to local store
          for (metadata in espBleMetadata){
            val espDevice = Wrappers.createDeviceNoScan(metadata.deviceName,
              ConversionHelpers.convertTransport(transport),
              ConversionHelpers.convertSecurity(security),
              null, null, null)
            espDevice.bluetoothDevice = metadata.bleDevice
            espDevice.primaryServiceUuid = metadata.serviceUuid
            // add
            storeDevice(espDevice,espDevice.deviceName)
            deviceNameList.add(espDevice.deviceName)
          }
        }
        else { // SoftAP
          // request perms and perform scan
          PermissionsHelper.requestSoftapScanPerms(ctx)
          val apList = Wrappers.searchSoftap(devicePrefix)
          for (ap in apList){
            // create the devices and store them
            val espDevice = Wrappers.createDeviceNoScan(ap.wifiName, ConversionHelpers.convertTransport(transport),
              ConversionHelpers.convertSecurity(security), null,null,null)
            espDevice.wifiDevice = ap
            // store
            storeDevice(espDevice,espDevice.deviceName)
            deviceNameList.add(espDevice.deviceName)
          }
        }

        // if device list is empty, report error
        if (deviceNameList.isEmpty()) {
          return@async PTSearchResult(false, null, PTExtendedError.ESP_DEVICE_NOT_FOUND.toDouble())
        }

        return@async PTSearchResult(true, deviceNameList.toTypedArray(), null)

      } catch (e : Exception){
        return@async PTSearchResult(false,null,handleExceptions(e).toDouble())
      }
    }
  }

  @RequiresPermission(allOf = [Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.BLUETOOTH_ADMIN, Manifest.permission.BLUETOOTH])
  override fun stopSearchingForESPDevices() {
    try {
      Wrappers.stopBleSearch()
    } catch(e : Exception){
     val errCode = handleExceptions(e)
      throw PTException(errCode)
    }
  }

  @RequiresPermission(allOf = [Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.BLUETOOTH_ADMIN, Manifest.permission.BLUETOOTH])
  override fun createESPDevice(
    deviceName: String,
    transport: PTTransport,
    security: PTSecurity,
    proofOfPossession: String?,
    softAPPassword: String?,
    username: String?
  ): Promise<PTResult> {
    return Promise.async {
      try {
        val password = softAPPassword ?: ""
        val device = Wrappers.createDevice(deviceName, ConversionHelpers.convertTransport(transport),
          ConversionHelpers.convertSecurity(security),
          proofOfPossession,password,username)
        // Store the device in our local store
        storeDevice(device,deviceName)
        return@async PTResult(true,null, null, null)
      } catch (e : Exception){
        return@async PTResult(false, handleExceptions(e).toDouble(), null, e.message)
      }
    }
  }

  override fun getESPDevice(deviceName: String): PTDeviceResult {
    try{
      val device = getDevice(deviceName)
      val isConnected = isESPDeviceSessionEstablished(deviceName).result
      val caps = device.deviceCapabilities?.filterNotNull()?.toTypedArray()
      val deviceData = PTDevice(deviceName,ConversionHelpers.convertSecurity(device.securityType),
      ConversionHelpers.convertTransport(device.transportType), isConnected, device.userName,
        device.versionInfo, caps, null)
      return PTDeviceResult(true,deviceData)
    } catch (e : Exception){
      return PTDeviceResult(false,null)
    }
  }

  override fun doesESPDeviceExist(deviceName: String): Boolean {
    return devices.containsKey(deviceName)
  }

  override fun scanWifiListOfESPDevice(deviceName: String): Promise<PTWifiScanResult> {
    return Promise.async {
      try {
        val device = getDevice(deviceName)
        val results = Wrappers.scanWifiNetworks(device)
        val jsResults = mutableListOf<PTWifiEntry>()
        // cast the results
        for(result in results){
          val entry = PTWifiEntry(result.wifiName,result.rssi.toDouble(),
            result.security.toDouble(),"",0.0)
          jsResults.add(entry)
        }
        return@async PTWifiScanResult(true,jsResults.toTypedArray(),null, null, null)
      } catch (e : Exception){
        return@async PTWifiScanResult(false, null, handleExceptions(e).toDouble(), null, e.message)
      }
    }
  }

  override fun connectToESPDevice(deviceName: String): Promise<PTSessionResult> {
   return Promise.async {
     val disconnected = PTSessionResult(true, PTSessionStatus.DISCONNECTED, null, null, null)
     var device: ESPDevice? = null
     var started = 0
     // A disconnect during the connect wins: what the connect opened is closed again, and the
     // connect answers DISCONNECTED, also when it failed meanwhile.
     val disconnectedSince = { d: ESPDevice -> disconnectCount(d) != started }
     try {
       val found = getDevice(deviceName)
       device = found
       started = disconnectCount(found)
       // Closed until this connect succeeds; a failure leaves it closed.
       openSessions.remove(found)
       // first connect, check, then init session
       val connStatus = Wrappers.connectEspDevice(found) { disconnectedSince(found) }
       if (disconnectedSince(found)) {
         // The SDK's network callback may have been registered after the disconnect.
         Wrappers.releaseSdkWifiCallback(found)
         return@async disconnected
       }
       if(connStatus == PTSessionStatus.DISCONNECTED){
         return@async disconnected
       }
       // now init session
       val sessionStatus = Wrappers.initSessionEspDevice(found)
       if (disconnectedSince(found)) {
         Wrappers.releaseSdkWifiCallback(found)
         return@async disconnected
       }
       if(sessionStatus == PTSessionStatus.DISCONNECTED){
         return@async disconnected
       }
       // everything OK if we reached here
       if (!openUnlessDisconnected(found, started)) {
         Wrappers.releaseSdkWifiCallback(found)
         return@async disconnected
       }
       return@async PTSessionResult(true,PTSessionStatus.CONNECTED,null, null, null)
     } catch (e : Exception){
       val d = device
       if (d != null && disconnectedSince(d)) {
         Wrappers.releaseSdkWifiCallback(d)
         return@async disconnected
       }
       return@async PTSessionResult(false,null, handleExceptions(e).toDouble(), null, e.message)
     }
   }
  }

  override fun disconnectFromESPDevice(deviceName: String): PTResult {
    try {
        val device = getDevice(deviceName)
        // Also unregisters the SDK's network callback and unbinds the whole process.
        noteDisconnect(device)
        device.disconnectDevice()
        Wrappers.forgetSdkWifiCallback(device)
        return PTResult(true,null, null, null)
    } catch(e : Exception){
      return PTResult(false, handleExceptions(e).toDouble(), null, e.message)
    }
  }


  override fun provisionESPDevice(
    deviceName: String,
    ssid: String,
    password: String
  ): Promise<PTProvisionResult> {
    return Promise.async {
      try {
        val device = getDevice(deviceName)
        val result = Wrappers.provisionEspDevice(device,ssid,password)
        return@async PTProvisionResult(true,null, null, null)
      } catch (e : Exception){
        return@async  PTProvisionResult(false, handleExceptions(e).toDouble(), null, e.message)
      }
    }
  }

  override fun isESPDeviceSessionEstablished(deviceName: String): PTBooleanResult {
    try {
      val device = getDevice(deviceName)
      val result = openSessions.contains(device)
      return PTBooleanResult(true,result,null)
    } catch (e : Exception){
      return PTBooleanResult(false,null,handleExceptions(e).toDouble())
    }
  }

  override fun sendDataToESPDevice(
    deviceName: String,
    path: String,
    data: String
  ): Promise<PTStringResult> {
    return Promise.async {
      try {
        var byteData : ByteArray? = null

        // Safely decode the Base64 data
        try {
          byteData = Base64.decode(data, Base64.DEFAULT)
        } catch (e : Exception){
          return@async PTStringResult(false,null,
            PTExtendedError.RUNTIME_BAD_BASE64_DATA.toDouble(), null, null)
        }
        // actually send it
        val device = getDevice(deviceName)
        val resp = Wrappers.sendDataToEspDevice(device,path,byteData)
        // now try to encode the binary data to base64
        var respBase64 : String? = null
        try {
          // No line breaks, like iOS.
          respBase64 = Base64.encodeToString(resp ?: ByteArray(0), Base64.NO_WRAP)
        } catch (e : Exception){
          return@async PTStringResult(false,null,
            PTExtendedError.RUNTIME_BAD_BASE64_DATA.toDouble(), null, null)
        }
        // return the base64
        return@async PTStringResult(true,respBase64,null, null, null)
      } catch (e : Exception){
        return@async PTStringResult(false,null, handleExceptions(e).toDouble(), null, e.message)
      }
    }
  }

  override fun getIPv4AddressOfESPDevice(deviceName: String): PTStringResult { // candidate for removal
    return PTStringResult(false,null,0.0, null, null)
  }

  override fun getCurrentNetworkSSID(): Promise<PTStringResult> {
    return Promise.async {
      val ctx = getContext()
      PermissionsHelper.requestWifiStatePerms(ctx)
      try {
        val wifiManager = ctx.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val wifiInfo = wifiManager.connectionInfo
        val ssid = wifiInfo?.ssid
        // Android answers "<unknown ssid>" when it can't read the name (no Wi-Fi, or no location
        // permission). Fail with the code iOS uses for the same case.
        if (ssid == null || ssid == WifiManager.UNKNOWN_SSID) {
          return@async PTStringResult(false, null, PTExtendedError.RUNTIME_UNKNOWN_ERROR.toDouble(), null, null)
        }
        val cleanSsid = if (ssid.startsWith("\"") && ssid.endsWith("\"")) {
          ssid.substring(1, ssid.length - 1)
        } else {
          ssid
        }
        return@async PTStringResult(true, cleanSsid, null, null, null)
      } catch (e: Exception) {
        return@async PTStringResult(false, null, handleExceptions(e).toDouble(), null, e.message)
      }
    }
  }

  override fun requestLocationPermission() {
      getLocationHelper().requestPermission()
  }

  override fun registerLocationStatusCallback(callback: (level: PTLocationAccess) -> Promise<Boolean>): Double {
    return getLocationHelper().registerCallback(callback).toDouble()
  }

  override fun removeLocationStatusCallback(id: Double): Boolean {
    return getLocationHelper().removeCallback(id.toInt())
  }

  override fun getCurrentLocationStatus(): PTLocationAccess {
      return getLocationHelper().getCurrentPermission()
  }

  override fun nativeErrorToNumber(error: PTError): Double {
    return 0.0
  }

  override fun isJoinByPrefixSupported(): Boolean {
    return runCatching { PrefixJoin.isSupported(getContext()) }.getOrDefault(false)
  }

  // Join and leave act here, on the calling thread, before returning: on a thread pool a
  // leave called after a join could run first, find nothing, and leave the join running.
  override fun joinNetworkByPrefix(prefix: String): Promise<PTJoinCallResult> {
    val promise = Promise<PTJoinCallResult>()
    try {
      PrefixJoin.start(getContext(), prefix) { result -> promise.resolve(result) }
    } catch (e: Exception) {
      Log.e(TAG, "joinNetworkByPrefix failed: $e")
      promise.resolve(PTJoinCallResult(false, null, PTExtendedError.JOIN_FAILED.toDouble()))
    }
    return promise
  }

  override fun leaveNetworkByPrefix(prefix: String): Promise<PTResult> {
    val ctx = Wrappers.getContext()
    val held = PrefixJoin.leave(ctx, prefix)
    // Answer once the phone is really off the device's network, so the caller's next reading
    // of the Wi-Fi name can't see it. Nothing to wait for when the join held no network.
    if (ctx == null || held == null) return Promise.resolved(PTResult(true, null, null, null))
    return Promise.async {
      PrefixJoin.waitUntilGone(ctx, held)
      PTResult(true, null, null, null)
    }
  }
}
