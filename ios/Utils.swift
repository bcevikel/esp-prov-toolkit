//
//  Utils.swift
//  EspProvToolkit
//
//  Created by Berk Cevikel on 16.04.2025.
//

import Foundation
import ESPProvision
import CoreLocation

// We will map each error type from JS types to native types with convinience ctors

// ESP_PT_WifiScanError
// ESP_PT_ThreadScanError
// ESP_PT_SessionError
// ESP_PT_CSSError
// ESP_PT_ProvisionError



extension PTSecurity {
  init (from security : ESPSecurity){
    switch security {
    case .unsecure:
      self = PTSecurity.security0
    case .secure:
      self = PTSecurity.security1
    case .secure2:
      self = PTSecurity.security2
    }
  }
}

extension ESPSecurity{
  init(from security : PTSecurity){
    switch security {
    case .security0:
      self = ESPSecurity.unsecure
    case .security1:
      self = ESPSecurity.secure
    case .security2:
      self = ESPSecurity.secure2
    default:
      self = ESPSecurity.secure
    }
  }
}

extension PTTransport{
  init(from transport : ESPTransport){
    switch transport {
    case .ble:
      self = PTTransport.transportBle
    case .softap:
      self = PTTransport.transportSoftap
    }
  }
}

extension ESPTransport{
  init(from transport : PTTransport){
    switch transport {
    case .transportBle:
      self = ESPTransport.ble
    case .transportSoftap:
      self = ESPTransport.softap
    default:
      self = ESPTransport.softap
    }
  }
}


extension PTError {
  /// The code of any error a call ends with: the SDK's errors and the toolkit's own keep theirs,
  /// anything else is ESP_NATIVE_UNKNOWN_ERROR instead of a rejection without a code.
  static func code(of error: Error) -> Double {
    if let espError = error as? ESPError, espError.code > 0 {
      return Double(espError.code)
    }
    NSLog("EspProvToolkit: unknown native error: %@", String(describing: error))
    return Double(PTError.espNativeUnknownError.rawValue)
  }
}

extension PTWifiEntry{
  init(from wifiNetwork : ESPWifiNetwork){
    self = PTWifiEntry(ssid: wifiNetwork.ssid,
                           rssi: Double(wifiNetwork.rssi),
                           auth: Double(wifiNetwork.auth.rawValue),
                           bssid: wifiNetwork.bssid.toHexString(),
                           channel: Double(wifiNetwork.channel))
  }
}



extension PTSessionStatus{
  init(from sessionStatus : ESPSessionStatus){
    switch sessionStatus {
    case .connected:
      self = PTSessionStatus.connected
    case .disconnected:
      self = PTSessionStatus.disconnected
    case .failedToConnect:
      self = PTSessionStatus.disconnected

    }
  }
}




