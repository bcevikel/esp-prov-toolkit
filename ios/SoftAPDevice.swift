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
  /// How long connect waits for the device's version, tries in flight included. Right after a join iOS reports the network
  /// before the phone can reach the device: the first requests fail with -1009 "offline"
  /// (seen on an iPhone 14 Pro Max, iOS 26). A device that is reachable answers the first try.
  private static let versionGiveUp: TimeInterval = 10
  /// The pause between two tries.
  private static let versionRetryPause: TimeInterval = 0.5

  /// The version requests of connects still running. Touched on main only.
  private var running: [VersionRequest] = []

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
    let request = VersionRequest(giveUpAt: Date().addingTimeInterval(SoftAPDevice.versionGiveUp),
                                 completionHandler: completionHandler)
    DispatchQueue.main.async {
      self.running.append(request)
      // Each try can wait for the SDK's 30 s request timeout: give up at the deadline even
      // while a try is in flight. Its late answer is then ignored.
      DispatchQueue.main.asyncAfter(deadline: .now() + SoftAPDevice.versionGiveUp) {
        guard request.askingVersion else { return }
        self.finish(request, .failedToConnect(.versionInfoError(request.lastError ?? URLError(.timedOut))))
      }
      self.fetchVersion(request)
    }
  }

  /// Stops the version requests of running connects (a disconnect, or the device was replaced):
  /// no more tries, and those connects fail now. A connect already past its version request
  /// goes on with its session.
  func cancelConnect() {
    DispatchQueue.main.async {
      for request in self.running where request.askingVersion {
        self.finish(request, .failedToConnect(.versionInfoError(URLError(.cancelled))))
      }
    }
  }

  // Main only. The completion runs exactly once.
  private func finish(_ request: VersionRequest, _ status: ESPSessionStatus) {
    guard !request.completed else { return }
    request.completed = true
    running.removeAll { $0 === request }
    request.completionHandler(status)
  }

  // Main only. The request the SDK sends after joining: POST "ESP" to proto-ver.
  private func fetchVersion(_ request: VersionRequest) {
    guard request.askingVersion else { return }
    espSoftApTransport.SendConfigData(path: "proto-ver", data: Data("ESP".utf8)) { data, error in
      DispatchQueue.main.async {
        // Ended meanwhile: by the deadline, a disconnect, or a replacement.
        guard request.askingVersion else { return }
        guard let data = data, error == nil else {
          request.lastError = error
          if Date().addingTimeInterval(SoftAPDevice.versionRetryPause) < request.giveUpAt {
            DispatchQueue.main.asyncAfter(deadline: .now() + SoftAPDevice.versionRetryPause) {
              self.fetchVersion(request)
            }
          } else {
            self.finish(request, .failedToConnect(.versionInfoError(error ?? ESPRuntimeError.unknownError)))
          }
          return
        }
        request.versionReceived = true
        if let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? NSDictionary {
          self.versionInfo = json
          if let prov = json["prov"] as? NSDictionary, let capabilities = prov["cap"] as? [String] {
            self.capabilities = capabilities
          }
        }
        // Like the SDK, go on to the session even when the reply isn't JSON.
        self.initialiseSession(sessionPath: nil) { status in
          DispatchQueue.main.async { self.finish(request, status) }
        }
      }
    }
  }
}

/// One connect's state. Touched on main only.
private final class VersionRequest {
  let giveUpAt: Date
  let completionHandler: (ESPSessionStatus) -> Void
  var completed = false
  var versionReceived = false
  var lastError: Error?

  /// Still waiting for the device's version: the deadline and a cancel apply.
  var askingVersion: Bool { !completed && !versionReceived }

  init(giveUpAt: Date, completionHandler: @escaping (ESPSessionStatus) -> Void) {
    self.giveUpAt = giveUpAt
    self.completionHandler = completionHandler
  }
}
