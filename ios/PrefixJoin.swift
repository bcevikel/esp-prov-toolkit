//
//  PrefixJoin.swift
//  EspProvToolkit
//
//  Joins the device's open access point by name prefix: one system prompt for any match.
//  It reports what iOS answered and decides nothing: no retries, and no timeout the caller sees.
//

import Foundation
import NetworkExtension

final class PrefixJoin: @unchecked Sendable {
  static let shared = PrefixJoin()

  /// How often the current network is read after apply.
  private static let pollInterval: TimeInterval = 0.3
  /// Native backstop for that reading, so it stops even if the caller never leaves. The caller's
  /// own limit is far shorter; this only keeps a forgotten join from polling forever.
  private static let pollBackstop: TimeInterval = 120

  static var isSupported: Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    return true
    #endif
  }

  static func log(_ message: String) {
    NSLog("EspProvToolkit PrefixJoin: %@", message)
  }

  // All state below is only touched on the main queue.

  private var pending: ((PTJoinCallResult) -> Void)?
  // Each join gets a number, so the late callbacks of an ended join are ignored.
  private var attempt = 0
  // Joins whose apply hasn't answered yet, and those of them a leave ended.
  private var applying = Set<Int>()
  private var leftWhileApplying = Set<Int>()

  private static func answer(_ status: PTJoinStatus, name: String? = nil, systemCode: Int? = nil) -> PTJoinCallResult {
    let result = PTJoinResult(status: status, name: name, systemCode: systemCode.map { Double($0) })
    return PTJoinCallResult(success: true, result: result, error: nil)
  }

  private static func failure(_ error: PTError) -> PTJoinCallResult {
    return PTJoinCallResult(success: false, result: nil, error: Double(error.rawValue))
  }

  func join(prefix: String) async -> PTJoinCallResult {
    return await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        self.start(prefix: prefix) { result in
          continuation.resume(returning: result)
        }
      }
    }
  }

  private func start(prefix: String, done: @escaping (PTJoinCallResult) -> Void) {
    guard PrefixJoin.isSupported else {
      PrefixJoin.log("join refused: not supported (simulator)")
      done(PrefixJoin.failure(.joinNotSupported))
      return
    }
    // A new join ends a pending one. Its configuration stays: this apply replaces it.
    if pending != nil {
      PrefixJoin.log("join \(attempt) ended by a new join")
      finish(attempt, PrefixJoin.answer(.left))
    }
    attempt += 1
    let myAttempt = attempt
    pending = done
    applying.insert(myAttempt)

    let configuration = NEHotspotConfiguration(ssidPrefix: prefix)
    // Phone-tested: with joinOnce the app could not remove the configuration and the phone
    // stayed on the device. Kept instead, it expires by itself after a day; leave removes it.
    configuration.joinOnce = false
    configuration.lifeTimeInDays = NSNumber(value: 1)
    PrefixJoin.log("join \(myAttempt) prefix=\(prefix): apply")
    NEHotspotConfigurationManager.shared.apply(configuration) { error in
      DispatchQueue.main.async {
        self.applied(myAttempt, prefix: prefix, error: error)
      }
    }
  }

  private func applied(_ myAttempt: Int, prefix: String, error: Error?) {
    let nsError = error as NSError?
    PrefixJoin.log("join \(myAttempt) apply answered: \(nsError.map { "\($0.domain) \($0.code)" } ?? "no error")")
    applying.remove(myAttempt)
    if leftWhileApplying.remove(myAttempt) != nil, myAttempt == attempt {
      // A leave ran while the prompt was up; iOS may have stored the configuration since.
      removeConfigurations(prefix: prefix) { _ in }
    }
    guard myAttempt == attempt, pending != nil else { return }
    if let nsError = nsError {
      guard nsError.domain == NEHotspotConfigurationErrorDomain else {
        finish(myAttempt, PrefixJoin.failure(.joinFailed))
        return
      }
      // 13 alreadyAssociated: the phone is on a matching network already; read its name below.
      // Every other code goes to the caller unchanged (7 user denied, 11 unknown, ...).
      if nsError.code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
        finish(myAttempt, PrefixJoin.answer(.systemError, systemCode: nsError.code))
        return
      }
    }
    // Apply's answer only means "stored": iOS never says whether it found a matching network,
    // so read the current network until the phone is on one, the join ends, or the backstop.
    let deadline = Date().addingTimeInterval(PrefixJoin.pollBackstop)
    poll(myAttempt, prefix: prefix, deadline: deadline, lastSeen: nil)
  }

  private func poll(_ myAttempt: Int, prefix: String, deadline: Date, lastSeen: String?) {
    guard myAttempt == attempt, pending != nil else { return }
    NEHotspotNetwork.fetchCurrent { network in
      DispatchQueue.main.async {
        guard myAttempt == self.attempt, self.pending != nil else { return }
        let ssid = network?.ssid
        if ssid != lastSeen {
          PrefixJoin.log("join \(myAttempt) current network: \(ssid ?? "none")")
        }
        if let ssid = ssid, ssid.hasPrefix(prefix) {
          self.finish(myAttempt, PrefixJoin.answer(.joined, name: ssid))
          return
        }
        if Date() >= deadline {
          PrefixJoin.log("join \(myAttempt) backstop: no matching network")
          self.finish(myAttempt, PrefixJoin.answer(.unavailable))
          return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + PrefixJoin.pollInterval) {
          self.poll(myAttempt, prefix: prefix, deadline: deadline, lastSeen: ssid)
        }
      }
    }
  }

  private func finish(_ myAttempt: Int, _ result: PTJoinCallResult) {
    guard myAttempt == attempt, let done = pending else { return }
    pending = nil
    done(result)
  }

  /// Ends a pending join (it resolves LEFT) and removes the app's configurations for the prefix.
  /// Safe with nothing joined.
  func leave(prefix: String) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      DispatchQueue.main.async {
        if self.pending != nil {
          if self.applying.contains(self.attempt) {
            self.leftWhileApplying.insert(self.attempt)
          }
          self.finish(self.attempt, PrefixJoin.answer(.left))
        }
        self.removeConfigurations(prefix: prefix) { removed in
          PrefixJoin.log("leave prefix=\(prefix): removed \(removed.sorted())")
          continuation.resume()
        }
      }
    }
  }

  /// Removes every configuration this app added whose name starts with the prefix: the
  /// prefix configuration, and the matched names iOS lists for it. It also cleans up after an
  /// app that was killed mid-join. iOS lets an app remove only what it added itself.
  private func removeConfigurations(prefix: String, done: @escaping ([String]) -> Void) {
    NEHotspotConfigurationManager.shared.getConfiguredSSIDs { ssids in
      DispatchQueue.main.async {
        var names = Set(ssids.filter { $0.hasPrefix(prefix) })
        names.insert(prefix)
        for name in names {
          NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: name)
        }
        done(Array(names))
      }
    }
  }
}
