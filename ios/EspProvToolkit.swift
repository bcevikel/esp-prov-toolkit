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
    devices[key] = device;
    devicesLock.unlock()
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
      do{
        // activate scan bool
        EspProvToolkit.isBLEScanActive = true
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
        
      } catch let error as ESPDeviceCSSError {
        // propagate this error via our return interface
        return PTSearchResult(success: false, deviceNames: nil, error: Double(PTError(from: error).rawValue))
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
          return PTResult(success: true, error: nil)
        }
        let device = try await ESPProvisionManager.shared.createESPDeviceAsync(deviceName: deviceName,
                                                                               transport: ESPTransport(from: transport),
                                                                               security: ESPSecurity(from: security),
                                                                               proofOfPossession: proofOfPossession,
                                                                               softAPPassword: softAPPassword,
                                                                               username: username)
        EspProvToolkit.storeDeviceEntry(device, withkey: deviceName)
        return PTResult(success: true, error: nil)
        
      } catch (let error as ESPDeviceCSSError){
        return PTResult(success: false, error: Double(PTError(from: error).rawValue))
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
        return PTWifiScanResult(success: true, networks: jsWifiList, error: nil)
        
      } catch (let scanError as ESPWiFiScanError){
        return PTWifiScanResult(success: false, networks: nil, error: Double(PTError(from: scanError).rawValue))
      } catch (let rtimeError as ESPRuntimeError){
        return PTWifiScanResult(success: false, networks: nil, error: Double(PTError(from: rtimeError).rawValue))
      }
      
    }
  }
  
  func connectToESPDevice(deviceName: String) throws -> NitroModules.Promise<PTSessionResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        // Closed until this connect succeeds; a failure leaves it closed.
        EspProvToolkit.setSessionOpen(device, false)
        let sessionStatus = try await device.connectAsync()
        EspProvToolkit.setSessionOpen(device, EspProvToolkit.isConnected(sessionStatus))
        return PTSessionResult(success: true, status: PTSessionStatus(from: sessionStatus), error: nil)
        
      } catch(let sessionErr as ESPSessionError){
        return PTSessionResult(success: false, status: nil, error: Double(PTError(from: sessionErr).rawValue))
        
      } catch (let rtimeError as ESPRuntimeError){
        return PTSessionResult(success: false, status: nil, error: Double(PTError(from: rtimeError).rawValue))
      }
    }
  }
  
  func disconnectFromESPDevice(deviceName: String) throws -> PTResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      EspProvToolkit.setSessionOpen(device, false)
      device.disconnect()
      return PTResult(success: true, error: nil)
      
    } catch(let rtimeError as ESPRuntimeError){
      return PTResult(success: false, error: Double(PTError(from: rtimeError).rawValue))
    }
  }
  
  func createSessionWithESPDevice(deviceName: String) throws -> NitroModules.Promise<PTSessionResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        
        EspProvToolkit.setSessionOpen(device, false)
        let sessionStatus = try await device.initialiseSessionAsync(sessionPath: nil)
        EspProvToolkit.setSessionOpen(device, EspProvToolkit.isConnected(sessionStatus))
        return PTSessionResult(success: true, status: PTSessionStatus(from: sessionStatus), error: nil)
      } catch(let sessionError as ESPSessionError){
        return PTSessionResult(success: false, status: nil, error: Double(PTError(from: sessionError).rawValue))
      } catch(let rtimeError as ESPRuntimeError){
        return PTSessionResult(success: false, status: nil, error: Double(PTError(from: rtimeError).rawValue))
      }    }
  }
  
  func provisionESPDevice(deviceName: String, ssid: String, password: String) throws -> NitroModules.Promise<PTProvisionResult> {
    return Promise.async{
      do{
        let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
        
        _ = try await device.provisionAsync(ssid: ssid, passcode: password)
        return PTProvisionResult(success: true, error: nil)
      }
      catch(let provError as ESPProvisionError){
        return PTProvisionResult(success: false, error: Double(PTError(from: provError).rawValue))
      } catch (let rtimeError as ESPRuntimeError){
        return PTProvisionResult(success: false, error: Double(PTError(from: rtimeError).rawValue))
      }
    }
  }
  func isESPDeviceSessionEstablished(deviceName: String) throws -> PTBooleanResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      return PTBooleanResult(success: true, result: EspProvToolkit.isSessionOpen(device), error: nil)
    } catch (let rtimeError as ESPRuntimeError){
      return PTBooleanResult(success: false, result: nil, error: Double(PTError(from: rtimeError).rawValue))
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
        return PTStringResult(success: true, str: resp_base64, error: nil)

      } catch (let sessionError as ESPSessionError){
        return PTStringResult(success: false, str: nil, error: Double(PTError(from : sessionError).rawValue))
      } catch (let rtimeError as ESPRuntimeError){
        return PTStringResult(success: false, str: nil, error: Double(PTError(from: rtimeError).rawValue))
      }
    }
  }
  
  func getIPv4AddressOfESPDevice(deviceName: String) throws -> PTStringResult {
    do{
      let device = try EspProvToolkit.getDeviceEntry(forKey: deviceName)
      return PTStringResult(success: true, str: device.wifiConnectedIp4Addr(), error: nil)
    } catch {
      return PTStringResult(success: false, str: nil, error: Double(PTError.runtimeUnknownError.rawValue))
    }
  }
  
  func getCurrentNetworkSSID() -> Promise<PTStringResult> {
      return Promise.async {
          let network = await NEHotspotNetwork.fetchCurrent()
          if let ssid = network?.ssid {
              return PTStringResult(success: true, str: ssid, error: nil)
          }
          return PTStringResult(success: false, str: nil, error: Double(PTError.runtimeUnknownError.rawValue))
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

  func joinNetworkByPrefix(prefix: String) throws -> Promise<PTJoinCallResult> {
    return Promise.async {
      return await PrefixJoin.shared.join(prefix: prefix)
    }
  }

  func leaveNetworkByPrefix(prefix: String) throws -> Promise<PTResult> {
    return Promise.async {
      await PrefixJoin.shared.leave(prefix: prefix)
      return PTResult(success: true, error: nil)
    }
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
