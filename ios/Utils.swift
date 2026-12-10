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


/// What a failed call reports: its PTError code, and the OS's own code and message behind it,
/// so a field report can tell "timed out" (-1001) from "can't reach the device" (-1004).
struct NativeFailure {
  let code: Double
  let systemCode: Double?
  let message: String?

  /// The SDK's errors and the toolkit's own keep their code; anything else is
  /// ESP_NATIVE_UNKNOWN_ERROR instead of a rejection without a code.
  init(_ error: Error) {
    if let espError = error as? ESPError, espError.code > 0 {
      code = Double(espError.code)
    } else {
      NSLog("EspProvToolkit: unknown native error: %@", String(describing: error))
      code = Double(PTError.espNativeUnknownError.rawValue)
    }
    if let underlying = NativeFailure.underlying(error) as NSError? {
      systemCode = Double(underlying.code)
      message = "\(underlying.domain) \(underlying.code): \(underlying.localizedDescription)"
    } else if let espError = error as? ESPError {
      systemCode = nil
      message = espError.description
    } else {
      systemCode = nil
      message = String(describing: error)
    }
  }

  /// The OS error inside the SDK's errors that carry one (the transport's URLError, mostly).
  private static func underlying(_ error: Error) -> Error? {
    if let sessionError = error as? ESPSessionError {
      switch sessionError {
      case .sendDataError(let inner), .versionInfoError(let inner):
        return inner
      default:
        return nil
      }
    }
    if let provisionError = error as? ESPProvisionError {
      switch provisionError {
      case .configurationError(let inner), .wifiStatusError(let inner):
        return inner
      default:
        return nil
      }
    }
    if let scanError = error as? ESPWiFiScanError, case .scanRequestError(let inner) = scanError {
      return inner
    }
    return nil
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




