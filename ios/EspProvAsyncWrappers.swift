//
//  EspProvAsyncWrappers.swift
//  EspProvToolkit
//
//  Created by Berk Cevikel on 16.04.2025.
//

import Foundation
import ESPProvision



extension ESPProvisionManager {
  
  func createESPDeviceAsync(
          deviceName: String,
          transport: ESPTransport,
          security: ESPSecurity,
          proofOfPossession: String?,
          softAPPassword: String?,
          username: String?) async throws -> ESPDevice {
            
            // Safety check so that resume NEVER gets called more than once.
            var hasResumed = false
            return try await withCheckedThrowingContinuation { continuation in
              self.createESPDevice(deviceName: deviceName,
                                   transport: transport,
                                   security: security,
                                   proofOfPossession: proofOfPossession,
                                   softAPPassword: softAPPassword,
                                   username: username) { espDevice, espError in
                // At this point, the call resolved and we need to resume
                guard !hasResumed else { return }
                hasResumed = true
                if let device = espDevice{
                  continuation.resume(returning: device)
                } else if let error = espError {
                  continuation.resume(throwing: error)
                } else{
                  continuation.resume(throwing: ESPRuntimeError.badClosureArgs)
                }
                
              }
            }
  }
  
  func searchESPDevicesAsync(devicePrefix : String,
                             transport : ESPTransport,
                             security : ESPSecurity = ESPSecurity.secure) async throws -> [ESPDevice] {
    // Safety check so that resume NEVER gets called more than once.
    var hasResumed = false
    return try await withCheckedThrowingContinuation { continuation in
      self.searchESPDevices(devicePrefix: devicePrefix,
                            transport: transport,
                            security: security) { espDevices, espError in
        // At this point, the call resolved and we need to resume
        guard !hasResumed else { return }
        hasResumed = true
        if let devices = espDevices{
          continuation.resume(returning: devices)
        } else if let error = espError {
          continuation.resume(throwing: error)
        } else{
          continuation.resume(throwing: ESPRuntimeError.badClosureArgs)
        }

      }
      
    }
    
  }
}


/// Runs its body once, from whichever thread comes first: a continuation resumes only once.
final class ResumeOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false

  func run(_ body: () -> Void) {
    lock.lock()
    let first = !done
    done = true
    lock.unlock()
    if first { body() }
  }
}

/// Answers the SDK's questions for credentials with none. Without a delegate the SDK never
/// answers a connect when the device asks for a proof of possession or a user name that wasn't
/// given; with this one, that connect fails instead.
struct NoCredentialsDelegate: ESPDeviceConnectionDelegate {
  func getProofOfPossesion(forDevice: ESPDevice, completionHandler: @escaping (String) -> Void) {
    completionHandler("")
  }

  func getUsername(forDevice: ESPDevice, completionHandler: @escaping (String?) -> Void) {
    completionHandler(nil)
  }
}

extension ESPDevice {
  
  func connectAsync() async throws -> ESPSessionStatus {
    // Safety check so that resume NEVER gets called more than once.
    var hasResumed = false
    return try await withCheckedThrowingContinuation { continuation in
      self.connect(delegate: NoCredentialsDelegate()) { espStatus in
        // At this point, the call resolved and we need to resume
        guard !hasResumed else { return }
        hasResumed = true
        switch espStatus{
        case .connected,.disconnected:
          continuation.resume(returning: espStatus)
        case .failedToConnect(let espSessionError):
          continuation.resume(throwing: espSessionError)
        }
      }
    }
  }
  
  func sendDataAsync(path : String, data : Data) async throws -> Data{
    // Safety check so that resume NEVER gets called more than once.
    var hasResumed = false
    return try await withCheckedThrowingContinuation { continuation in
      self.sendData(path: path, data: data) { espData, espError in
        guard !hasResumed else { return }
        hasResumed = true
        
        if let data = espData{
          continuation.resume(returning: data)
        } else if let error = espError {
          continuation.resume(throwing: error)
        } else{
          continuation.resume(throwing: ESPRuntimeError.badClosureArgs)
        }
        
      }
    }
  }
  
  /// A backstop for sending the Wi-Fi credentials: while the device answers "connecting", the
  /// SDK asks it again every 5 s without limit. Longer than any caller's own limit; the SDK's
  /// polling itself can't be stopped.
  static let provisionBackstop: TimeInterval = 120

  func provisionAsync(ssid: String, passcode: String = "") async throws -> ESPProvisionStatus {
    let once = ResumeOnce()
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.main.asyncAfter(deadline: .now() + ESPDevice.provisionBackstop) {
        once.run { continuation.resume(throwing: ESPRuntimeError.operationtimedOut) }
      }
      self.provision(ssid: ssid, passPhrase: passcode) { espStatus in
        switch espStatus {
        case .configApplied:
          // The device is now joining the network; its answer comes next.
          break
        case .success:
          once.run { continuation.resume(returning: espStatus) }
        case .failure(let espProvError):
          once.run { continuation.resume(throwing: espProvError) }
        }
      }
    }
  }
  
  func scanWifiListAsync() async throws -> [ESPWifiNetwork] {
    // Safety check so that resume NEVER gets called more than once.
    var hasResumed = false
    return try await withCheckedThrowingContinuation { continuation in
      self.scanWifiList { wifiNetworks, espError in
        
        guard !hasResumed else { return }
        hasResumed = true
        
        if let networks = wifiNetworks{
          continuation.resume(returning: networks)
        } else if let error = espError {
          continuation.resume(throwing: error)
        } else{
          continuation.resume(throwing: ESPRuntimeError.badClosureArgs)
        }
        
      }
    }
  }
  
  func initialiseSessionAsync(sessionPath : String?) async throws -> ESPSessionStatus {
    // Safety check so that resume NEVER gets called more than once.
    var hasResumed = false
    return try await withCheckedThrowingContinuation { continuation in

      self.initialiseSession(sessionPath: sessionPath) { espStatus in
        
        guard !hasResumed else { return }
        hasResumed = true
        switch espStatus {
        case .connected, .disconnected:
          continuation.resume(returning: espStatus)
        case .failedToConnect(let sessionError):
          continuation.resume(throwing: sessionError)
        }
      }
    }
  }
  
}
