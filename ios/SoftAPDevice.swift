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
  /// How long the version request is tried again. Right after a join iOS reports the network
  /// before the phone can reach the device: the first requests fail with -1009 "offline"
  /// (seen on an iPhone 14 Pro Max, iOS 26). A device that is reachable answers the first try.
  private static let versionGiveUp: TimeInterval = 10
  /// The pause between two tries.
  private static let versionRetryPause: TimeInterval = 0.5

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
    fetchVersion(giveUpAt: Date().addingTimeInterval(SoftAPDevice.versionGiveUp), complete: complete)
  }

  // The request the SDK sends after joining: POST "ESP" to proto-ver.
  private func fetchVersion(giveUpAt: Date, complete: @escaping (ESPSessionStatus) -> Void) {
    espSoftApTransport.SendConfigData(path: "proto-ver", data: Data("ESP".utf8)) { data, error in
      guard let data = data, error == nil else {
        if Date().addingTimeInterval(SoftAPDevice.versionRetryPause) < giveUpAt {
          DispatchQueue.main.asyncAfter(deadline: .now() + SoftAPDevice.versionRetryPause) {
            self.fetchVersion(giveUpAt: giveUpAt, complete: complete)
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
