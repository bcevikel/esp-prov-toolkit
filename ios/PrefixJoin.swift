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
  /// After a leave, the longest wait for iOS to take the phone off the device, and how often to look.
  private static let leaveWait: TimeInterval = 3
  private static let leaveCheckInterval: TimeInterval = 0.2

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
  // A join answered JOINED since the last leave: the phone may be on the device because of us.
  private var mayHoldNetwork = false

  private static func answer(_ status: PTJoinStatus, name: String? = nil, systemCode: Int? = nil) -> PTJoinCallResult {
    let result = PTJoinResult(status: status, name: name, systemCode: systemCode.map { Double($0) })
    return PTJoinCallResult(success: true, result: result, error: nil)
  }

  private static func failure(_ error: PTError) -> PTJoinCallResult {
    return PTJoinCallResult(success: false, result: nil, error: Double(error.rawValue))
  }

  /// Starts a join; done gets iOS's answer later. Call on the main queue.
  func start(prefix: String, done: @escaping (PTJoinCallResult) -> Void) {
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
      removeConfigurations(prefix: prefix, unlessJoinAfter: myAttempt) { _ in }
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
          self.mayHoldNetwork = true
          self.finish(myAttempt, PrefixJoin.answer(.joined, name: ssid))
          return
        }
        if Date() >= deadline {
          PrefixJoin.log("join \(myAttempt) backstop: no matching network")
          self.finish(myAttempt, PrefixJoin.answer(.unavailable))
          // The stored configuration (kept a day) would otherwise let iOS take the phone onto
          // the device later, out of nowhere. Android's unavailable cleans up the same way.
          self.removeConfigurations(prefix: prefix, unlessJoinAfter: myAttempt) { _ in }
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

  /// Ends a pending join (it resolves LEFT), removes the app's configurations for the prefix,
  /// and calls done once the phone is off the device's network (at most leaveWait). Safe with
  /// nothing joined. Queues its work on the main queue at once, so a join and a leave act in the
  /// order they were called.
  func leave(prefix: String, done: @escaping () -> Void) {
    DispatchQueue.main.async {
      if self.pending != nil {
        if self.applying.contains(self.attempt) {
          self.leftWhileApplying.insert(self.attempt)
        }
        self.finish(self.attempt, PrefixJoin.answer(.left))
      }
      let joined = self.mayHoldNetwork
      self.mayHoldNetwork = false
      let myAttempt = self.attempt
      self.removeConfigurations(prefix: prefix, unlessJoinAfter: myAttempt) { listed in
        guard let listed = listed else {
          PrefixJoin.log("leave prefix=\(prefix): a new join started first, nothing removed")
          done()
          return
        }
        PrefixJoin.log("leave prefix=\(prefix): removed the prefix and \(listed.sorted())")
        // Nothing of ours had the phone on the device (a network joined in Settings stays):
        // nothing to wait for.
        guard joined || !listed.isEmpty else {
          done()
          return
        }
        self.waitUntilOff(prefix: prefix, attempt: myAttempt, started: Date(), done: done)
      }
    }
  }

  /// Waits until the current network no longer starts with the prefix, at most leaveWait.
  /// Removing a configuration only asks iOS to drop the network: a reading of the Wi-Fi name
  /// right after a leave could still see the device, and a new walk-through would then skip its
  /// join and connect over a network that is about to go. This reads the network the same way
  /// getCurrentNetworkSSID() does, so it sees what the caller's next reading would see.
  private func waitUntilOff(prefix: String, attempt myAttempt: Int, started: Date, done: @escaping () -> Void) {
    NEHotspotNetwork.fetchCurrent { network in
      DispatchQueue.main.async {
        let waited = Int(Date().timeIntervalSince(started) * 1000)
        guard let ssid = network?.ssid, ssid.hasPrefix(prefix) else {
          PrefixJoin.log("leave: off the device's network after \(waited) ms")
          done()
          return
        }
        // A new join wants the device's network: stop waiting for the phone to leave it.
        if myAttempt != self.attempt {
          PrefixJoin.log("leave: a new join started after \(waited) ms, stopped waiting")
          done()
          return
        }
        if Double(waited) >= PrefixJoin.leaveWait * 1000 {
          PrefixJoin.log("leave: still on \(ssid) after \(waited) ms, answering anyway")
          done()
          return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + PrefixJoin.leaveCheckInterval) {
          self.waitUntilOff(prefix: prefix, attempt: myAttempt, started: started, done: done)
        }
      }
    }
  }

  /// Removes every configuration this app added whose name starts with the prefix: the
  /// prefix configuration, and the matched names iOS lists for it. It also cleans up after an
  /// app that was killed mid-join. iOS lets an app remove only what it added itself.
  /// done gets the listed names, or nil when a join started after `myAttempt` before iOS listed
  /// them: that join's configuration is the one iOS has now, and removing it would leave the join
  /// waiting for a network that never comes.
  private func removeConfigurations(prefix: String, unlessJoinAfter myAttempt: Int, done: @escaping ([String]?) -> Void) {
    NEHotspotConfigurationManager.shared.getConfiguredSSIDs { ssids in
      DispatchQueue.main.async {
        guard myAttempt == self.attempt else {
          done(nil)
          return
        }
        let listed = ssids.filter { $0.hasPrefix(prefix) }
        for name in Set(listed).union([prefix]) {
          NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: name)
        }
        done(listed)
      }
    }
  }
}
