import NitroModules
import ESPProvision
import SystemConfiguration.CaptiveNetwork
import NetworkExtension

class EspProvToolkit: HybridEspProvToolkitSpec {
  // Static dict to store EspDevice instances. Calls come in on different threads: always
  // hold the lock.
  private static var devices : [String : ESPDevice]  = [:];
  private static let devicesLock = NSLock()
  
  static private func storeDeviceEntry(_ device : ESPDevice, withkey key: String){
    devicesLock.lock()
    let old = devices.updateValue(device, forKey: key)
    if let old = old, old !== device {
      // The replaced device is dropped: its session is no longer ours. Left in the set, a later
      // object at the same address would read open. Counting a disconnect also keeps a connect
      // of it still running from marking it open again.
      openSessions.remove(ObjectIdentifier(old))
      disconnects[ObjectIdentifier(old), default: 0] += 1
    }
    devicesLock.unlock()
    // A replaced device can't be reached from JS any more: stop its connect's version requests.
    if let old = old as? SoftAPDevice, old !== device {
      old.cancelConnect()
    }
  }
  
  // Due to a force unwrapping in EspProvision, we need to keep track if we are doing BLE Scan,
  // because if you call stop search while you are not searching, it will crash.
  static private var isBLEScanActive : Bool = false;
  
  // Devices whose session opened and was not closed since. The SDK's own check still says yes
  // after a SoftAP disconnect (that only removes a Wi-Fi configuration).
  private static var openSessions = Set<ObjectIdentifier>()

  static private func setSessionOpen(_ device: ESPDevice, _ open: Bool) {
    devicesLock.lock()
    if open {
      openSessions.insert(ObjectIdentifier(device))
    } else {
      openSessions.remove(ObjectIdentifier(device))
    }
    devicesLock.unlock()
  }

  static private func isSessionOpen(_ device: ESPDevice) -> Bool {
    devicesLock.lock()
    defer { devicesLock.unlock() }
    return openSessions.contains(ObjectIdentifier(device))
  }

  // How many times each device was disconnected. A connect notes it when it starts: if it
  // changed by the time the connect ends, a disconnect came in between and wins.
  private static var disconnects: [ObjectIdentifier: Int] = [:]

  static private func disconnectCount(_ device: ESPDevice) -> Int {
    devicesLock.lock()
    defer { devicesLock.unlock() }
    return disconnects[ObjectIdentifier(device), default: 0]
  }

  static private func noteDisconnect(_ device: ESPDevice) {
    devicesLock.lock()
    disconnects[ObjectIdentifier(device), default: 0] += 1
    openSessions.remove(ObjectIdentifier(device))
    devicesLock.unlock()
  }

  static private func disconnectedSince(_ device: ESPDevice, _ count: Int) -> Bool {
    return disconnectCount(device) != count
  }

  /// Marks the session open unless a disconnect came in since `count`; one step, so a
  /// disconnect can't land between the check and the mark. False when one did.
  static private func openUnlessDisconnected(_ device: ESPDevice, since count: Int, open: Bool) -> Bool {
    devicesLock.lock()
    defer { devicesLock.unlock() }
    guard disconnects[ObjectIdentifier(device), default: 0] == count else { return false }
    if open {
      openSessions.insert(ObjectIdentifier(device))
    }
    return true
  }

  private static let disconnectedDuringConnect =
    PTSessionResult(success: true, status: .disconnected, error: nil, systemCode: nil, message: nil)

  static private func isConnected(_ status: ESPSessionStatus) -> Bool {
    if case .connected = status { return true }
    return false
  }

  static private func getDeviceEntry(forKey key: String) throws -> ESPDevice{
    devicesLock.lock()
    let entry = devices[key]
    devicesLock.unlock()
    guard let device = entry else {
      throw ESPRuntimeError.doesNotExistLocally
    }
    return device
  }
  
  func searchForESPDevices(devicePrefix: String, transport: PTTransport, security: PTSecurity) throws -> NitroModules.Promise<PTSearchResult> {
    return Promise.async{
      // Only a BLE search has something to stop: a SoftAP search never creates the SDK's BLE
      // transport, and stopping without one crashes. The search is over once it answered.
      let isBLE = transport == .transportBle
      if isBLE { EspProvToolkit.isBLEScanActive = true }
      defer { if isBLE { EspProvToolkit.isBLEScanActive = false } }
      do{
        // get the devices from the search
        let devices = try await ESPProvisionManager.shared.searchESPDevicesAsync(devicePrefix: devicePrefix,
                                                                                 transport: ESPTransport(from: transport),
                                                                                 security: ESPSecurity(from: security) )
        var deviceNames : [String] = []
        // populate our local cache, and a list of strings for returning
        for device in devices {
          deviceNames.append(device.name)
          EspProvToolkit.storeDeviceEntry(device, withkey: device.name)
        }
        
        return PTSearchResult(success: true, deviceNames: deviceNames, error: nil)
        
      } catch {
        return PTSearchResult(success: false, deviceNames: nil, error: NativeFailure(error).code)
      }
    }
  }
  
  func stopSearchingForESPDevices() throws {
    // Make sure we dont cancel while scan is not active: the SDK crashes before any search.
    guard EspProvToolkit.isBLEScanActive else { return }
    ESPProvisionManager.shared.stopESPDevicesSearch()
    EspProvToolkit.isBLEScanActive = false
  }
  
  func createESPDevice(deviceName: String, transport: PTTransport, security: PTSecurity, proofOfPossession: String?, softAPPassword: String?, username: String?) throws -> NitroModules.Promise<PTResult> {
    return Promise.async{
      do{
        // A SoftAP session never asks iOS to join a network: the phone is already on the
        // device's network, joined by prefix or by the user in Settings.
        if transport == .transportSoftap {
          let device = SoftAPDevice(name: deviceName,
                                    security: ESPSecurity(from: security),
                                    transport: .softap,
                                    proofOfPossession: proofOfPossession,
                                    username: username,
                                    softAPPassword: softAPPassword)
          EspProvToolkit.storeDeviceEntry(device, withkey: deviceName)
          return PTResult(success: true, error: nil, systemCode: nil, message: nil)
        }
        let device = try await ESPProvisionManager.shared.createESPDeviceAsync(deviceName: deviceName,
                                                                               transport: ESPTransport(from: transport),
                                                                               security: ESPSecurity(from: security),
                                                                               proofOfPossession: proofOfPossession,
                                                                               softAPPassword: softAPPassword,
                                                                               username: username)
        EspProvToolkit.storeDeviceEntry(device, withkey: deviceName)
        return PTResult(success: true, error: nil, systemCode: nil, message: nil)
        
      } catch {
        let failure = NativeFailure(error)
        return PTResult(success: false, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
      
    }
  }
  
  func doesESPDeviceExist(deviceName: String) throws -> Bool {
    do {
      let _ = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      return true
    } catch {
      return false
    }
  }
  
  func scanWifiListOfESPDevice(deviceName: String) throws -> NitroModules.Promise<PTWifiScanResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        let wifiList = try await device.scanWifiListAsync()
        var jsWifiList : [PTWifiEntry] = []
        // construct the JS interface from the native entries
        for wifiNetwork in wifiList{
          jsWifiList.append(PTWifiEntry(from : wifiNetwork))
        }
        return PTWifiScanResult(success: true, networks: jsWifiList, error: nil, systemCode: nil, message: nil)
        
      } catch {
        let failure = NativeFailure(error)
        return PTWifiScanResult(success: false, networks: nil, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
      
    }
  }
  
  func connectToESPDevice(deviceName: String) throws -> NitroModules.Promise<PTSessionResult> {
    return Promise.async{
      var device: ESPDevice? = nil
      var started = 0
      do{
        let found = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        device = found
        started = EspProvToolkit.disconnectCount(found)
        // Closed until this connect succeeds; a failure leaves it closed.
        EspProvToolkit.setSessionOpen(found, false)
        let sessionStatus = try await found.connectAsync()
        // A disconnect during the connect wins: close what the connect opened, answer DISCONNECTED.
        guard EspProvToolkit.openUnlessDisconnected(found, since: started,
                                                    open: EspProvToolkit.isConnected(sessionStatus)) else {
          found.disconnect()
          return EspProvToolkit.disconnectedDuringConnect
        }
        return PTSessionResult(success: true, status: PTSessionStatus(from: sessionStatus), error: nil, systemCode: nil, message: nil)
        
      } catch {
        // A connect that fails after a disconnect was asked for answers DISCONNECTED too.
        if let device = device, EspProvToolkit.disconnectedSince(device, started) {
          return EspProvToolkit.disconnectedDuringConnect
        }
        let failure = NativeFailure(error)
        return PTSessionResult(success: false, status: nil, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
    }
  }
  
  func disconnectFromESPDevice(deviceName: String) throws -> PTResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      EspProvToolkit.noteDisconnect(device)
      // A connect still asking for the version stops trying.
      (device as? SoftAPDevice)?.cancelConnect()
      device.disconnect()
      return PTResult(success: true, error: nil, systemCode: nil, message: nil)
      
    } catch {
      let failure = NativeFailure(error)
      return PTResult(success: false, error: failure.code, systemCode: failure.systemCode, message: failure.message)
    }
  }
  
  func createSessionWithESPDevice(deviceName: String) throws -> NitroModules.Promise<PTSessionResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        
        EspProvToolkit.setSessionOpen(device, false)
        let sessionStatus = try await device.initialiseSessionAsync(sessionPath: nil)
        EspProvToolkit.setSessionOpen(device, EspProvToolkit.isConnected(sessionStatus))
        return PTSessionResult(success: true, status: PTSessionStatus(from: sessionStatus), error: nil, systemCode: nil, message: nil)
      } catch {
        let failure = NativeFailure(error)
        return PTSessionResult(success: false, status: nil, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
    }
  }
  
  func provisionESPDevice(deviceName: String, ssid: String, password: String) throws -> NitroModules.Promise<PTProvisionResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        
        _ = try await device.provisionAsync(ssid: ssid, passcode: password)
        return PTProvisionResult(success: true, error: nil, systemCode: nil, message: nil)
      }
      catch {
        let failure = NativeFailure(error)
        return PTProvisionResult(success: false, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
    }
  }
  func isESPDeviceSessionEstablished(deviceName: String) throws -> PTBooleanResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      return PTBooleanResult(success: true, result: EspProvToolkit.isSessionOpen(device), error: nil)
    } catch {
      return PTBooleanResult(success: false, result: nil, error: NativeFailure(error).code)
    }
  }
  
  func sendDataToESPDevice(deviceName: String, path: String, data: String) throws -> NitroModules.Promise<PTStringResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName);
        // First check if it's valid base64 data
        guard let decodedData = Data(base64Encoded: data) else {
          throw ESPRuntimeError.badBase64Data
        }
        // Send it to device and get response
        let response = try await device.sendDataAsync(path: path, data: decodedData)
        let resp_base64 = response.base64EncodedString()
        return PTStringResult(success: true, str: resp_base64, error: nil, systemCode: nil, message: nil)

      } catch {
        let failure = NativeFailure(error)
        return PTStringResult(success: false, str: nil, error: failure.code, systemCode: failure.systemCode, message: failure.message)
      }
    }
  }
  
  func getIPv4AddressOfESPDevice(deviceName: String) throws -> PTStringResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      return PTStringResult(success: true, str: device.wifiConnectedIp4Addr(), error: nil, systemCode: nil, message: nil)
    } catch {
      return PTStringResult(success: false, str: nil, error: Double(PTError.runtimeUnknownError.rawValue), systemCode: nil, message: nil)
    }
  }
  
  func getCurrentNetworkSSID() -> Promise<PTStringResult> {
      return Promise.async {
          let network = await NEHotspotNetwork.fetchCurrent()
          if let ssid = network?.ssid {
              return PTStringResult(success: true, str: ssid, error: nil, systemCode: nil, message: nil)
          }
          return PTStringResult(success: false, str: nil, error: Double(PTError.runtimeUnknownError.rawValue), systemCode: nil, message: nil)
      }
  }
  
  
  func requestLocationPermission() throws {
    LocationHelper.shared.requestLocationPermission()
  }
  
  
  func registerLocationStatusCallback(callback: @escaping (PTLocationAccess) -> NitroModules.Promise<Bool>) throws -> Double {
    return Double(LocationHelper.shared.registerLocationCallback(callback: callback))
  }
  
  func removeLocationStatusCallback(id: Double) throws -> Bool {
    return LocationHelper.shared.removeLocationCallback(id: Int(id))
  }
  
  func nativeErrorToNumber(error: PTError) throws -> Double {
    return Double(error.rawValue)
  }
  
  
  func isJoinByPrefixSupported() throws -> Bool {
    return PrefixJoin.isSupported
  }

  // Join and leave queue their work on the main queue here, before returning, so they act in
  // the order JS called them: inside a Task, a leave called after a join could run first.
  func joinNetworkByPrefix(prefix: String) throws -> Promise<PTJoinCallResult> {
    let promise = Promise<PTJoinCallResult>()
    DispatchQueue.main.async {
      PrefixJoin.shared.start(prefix: prefix) { result in
        promise.resolve(withResult: result)
      }
    }
    return promise
  }

  // Answers once the phone is off the device's network (at most 3 s), not when iOS was asked.
  func leaveNetworkByPrefix(prefix: String) throws -> Promise<PTResult> {
    let promise = Promise<PTResult>()
    PrefixJoin.shared.leave(prefix: prefix) {
      promise.resolve(withResult: PTResult(success: true, error: nil, systemCode: nil, message: nil))
    }
    return promise
  }

  func getCurrentLocationStatus() throws -> PTLocationAccess {
    return LocationHelper.shared.getCurrentLocationAcces()
  }
  
  func getESPDevice(deviceName: String) throws -> PTDeviceResult {
    do {
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      
      // Safely handle optional versionInfo
      let versionStr: String?
      if let versionInfo = device.versionInfo {
        let versionData = try? JSONSerialization.data(withJSONObject: versionInfo)
        versionStr = versionData.flatMap { String(data: $0, encoding: .utf8) }
      } else {
        versionStr = nil
      }
      
      // Safely handle optional advertisementData
      let advString: String? = nil
      return PTDeviceResult(
        success: true,
        result: PTDevice(
          name: device.name,
          security: PTSecurity(from: device.security),
          transport: PTTransport(from: device.transport),
          connected: EspProvToolkit.isSessionOpen(device),
          username: device.username,
          versionInfo: versionStr,
          capabilities: device.capabilities,
          advertisementData: advString
        )
      )
    } catch {
      return PTDeviceResult(success: false, result: nil)
    }
  }
  
}
