//
//  SoftAPDevice.swift
//  EspProvToolkit
//
//  A SoftAP device whose connect never asks iOS to join a network.
//

import Foundation
import ESPProvision

/// The phone is already on the device's network (joined by prefix, or by the user in Settings),
/// so connect only asks the device for its version and capabilities, then starts the session,
/// like the SDK does after joining.
///
/// Espressif's own connect applies an exact-name hotspot configuration (a second system prompt)
/// and then always waits 5 s: its check for the current network uses CNCopyCurrentNetworkInfo,
/// which returns NULL for apps built with the iOS 19+ SDK.
final class SoftAPDevice: ESPDevice {
  /// Tries of the version request, 1 s apart.
  private static let versionTries = 3

  override func connect(delegate: ESPDeviceConnectionDelegate? = nil, completionHandler: @escaping (ESPSessionStatus) -> Void) {
    guard transport == .softap else {
      super.connect(delegate: delegate, completionHandler: completionHandler)
      return
    }
    // The SDK's own retries call connect without a delegate; never leave it without one.
    self.delegate = delegate ?? NoCredentialsDelegate()
    if espSoftApTransport == nil {
      // Same base URL the SDK uses (ESPUtility.baseUrl).
      let baseUrl = Bundle.main.infoDictionary?["WifiBaseUrl"] as? String ?? "192.168.4.1:80"
      espSoftApTransport = ESPSoftAPTransport(baseUrl: baseUrl)
    }
    // The completion runs exactly once, on main.
    var completed = false
    let complete: (ESPSessionStatus) -> Void = { status in
      DispatchQueue.main.async {
        guard !completed else { return }
        completed = true
        completionHandler(status)
      }
    }
    fetchVersion(tryNumber: 1, complete: complete)
  }

  // The request the SDK sends after joining: POST "ESP" to proto-ver.
  private func fetchVersion(tryNumber: Int, complete: @escaping (ESPSessionStatus) -> Void) {
    espSoftApTransport.SendConfigData(path: "proto-ver", data: Data("ESP".utf8)) { data, error in
      guard let data = data, error == nil else {
        if tryNumber < SoftAPDevice.versionTries {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.fetchVersion(tryNumber: tryNumber + 1, complete: complete)
          }
        } else {
          complete(.failedToConnect(.versionInfoError(error ?? ESPRuntimeError.unknownError)))
        }
        return
      }
      if let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? NSDictionary {
        self.versionInfo = json
        if let prov = json["prov"] as? NSDictionary, let capabilities = prov["cap"] as? [String] {
          self.capabilities = capabilities
        }
      }
      // Like the SDK, go on to the session even when the reply isn't JSON.
      DispatchQueue.main.async {
        self.initialiseSession(sessionPath: nil) { status in
          complete(status)
        }
      }
    }
  }
}
