// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Foundation
import WebKit

/// Compiles Sight's bundled network rules before a web navigation is allowed.
/// Private sessions use only the shared, host-independent list.
@MainActor
final class TrackerProtection {
  private let store: WKContentRuleListStore?
  private let domains: [String]
  private var pending: Task<WKContentRuleList?, Never>?
  private var compiled: WKContentRuleList?
  private var profileJobs: [String: Task<WKContentRuleList?, Never>] = [:]

  convenience init(domains: [String] = TrackerProtection.trackerDomains) {
    self.init(store: .default(), domains: domains)
  }

  init(
    store: WKContentRuleListStore?,
    domains: [String] = TrackerProtection.trackerDomains
  ) {
    self.store = store
    self.domains = domains
  }

  /// Concurrent callers await one lookup/compile. A failed attempt remains retryable.
  func prepare() async -> WKContentRuleList? {
    if let compiled { return compiled }
    if let pending { return await pending.value }
    guard let store, let json = Self.ruleJSON(domains: domains) else { return nil }
    let digest = SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
    let identifier = "sight-tracker-v1-" + digest
    let job = Task<WKContentRuleList?, Never> {
      if let cached = try? await store.contentRuleList(forIdentifier: identifier) { return cached }
      return try? await store.compileContentRuleList(
        forIdentifier: identifier, encodedContentRuleList: json)
    }
    pending = job
    compiled = await job.value
    pending = nil
    return compiled
  }

  /// Compiles exact top-host exceptions for one regular profile. Each replacement overwrites
  /// the same WebKit store entry; the final removal deletes it. Serialize writes per profile
  /// so an older compilation cannot finish last and restore an obsolete exception.
  func prepareRegular(profile: UUID?, excepting hosts: Set<String>) async -> WKContentRuleList? {
    guard let store else { return nil }
    let identifier = "sight-tracker-regular-" + (profile?.uuidString ?? "default")
    let preceding = profileJobs[identifier]
    let job = Task<WKContentRuleList?, Never> {
      _ = await preceding?.value
      if hosts.isEmpty {
        try? await store.removeContentRuleList(forIdentifier: identifier)
        return await prepare()
      }
      guard let json = Self.ruleJSON(domains: domains, regularExceptions: hosts) else { return nil }
      return try? await store.compileContentRuleList(
        forIdentifier: identifier, encodedContentRuleList: json)
    }
    profileJobs[identifier] = job
    let result = await job.value
    if profileJobs[identifier] == job { profileJobs[identifier] = nil }
    return result
  }

  static func canRepresent(host: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._:-")
    return !host.isEmpty && host.unicodeScalars.allSatisfy(allowed.contains)
  }

  static func ruleJSON(domains: [String], regularExceptions: Set<String> = []) -> String? {
    let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    guard !domains.isEmpty,
      domains.allSatisfy({ domain in
        domain.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
          !label.isEmpty && label.unicodeScalars.allSatisfy(hostCharacters.contains)
        }
      })
    else { return nil }
    guard regularExceptions.allSatisfy({ canRepresent(host: $0) }) else { return nil }
    let exceptions = regularExceptions.sorted().map { host in
      let literal = host.replacingOccurrences(of: ".", with: "\\.")
      let authority = host.contains(":") ? "\\[\(literal)\\]" : literal
      return "^https?://([^/@]*@)?\(authority)(:[0-9]+)?/"
    }
    let rules: [[String: Any]] = domains.map { domain in
      let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
      // Match the authority only. A leading userinfo section, when present, ends at @.
      let filter = "^https?://([^/@]*@)?([^./:@]+\\.)*\(escaped)\\.?(:[0-9]+)?/"
      var trigger: [String: Any] = ["url-filter": filter, "load-type": ["third-party"]]
      if !exceptions.isEmpty { trigger["unless-top-url"] = exceptions }
      return ["trigger": trigger, "action": ["type": "block"]]
    }
    guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
    else {
      return nil
    }
    return String(decoding: data, as: UTF8.self)
  }

  // Network domains from Search's Shield.swift at 10ed7b29db4b90f60fd9abf31355b073d2d5bec4.
  // MIT License
  // Copyright (c) 2026 Office Commun
  //
  // Permission is hereby granted, free of charge, to any person obtaining a copy
  // of this software and associated documentation files (the "Software"), to deal
  // in the Software without restriction, including without limitation the rights
  // to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
  // copies of the Software, and to permit persons to whom the Software is
  // furnished to do so, subject to the following conditions:
  //
  // The above copyright notice and this permission notice shall be included in all
  // copies or substantial portions of the Software.
  //
  // THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  // IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  // FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
  // AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  // LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
  // OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
  // SOFTWARE.
  nonisolated static let trackerDomains = [
    "doubleclick.net", "googlesyndication.com", "googleadservices.com",
    "googletagservices.com", "google-analytics.com", "googletagmanager.com",
    "adservice.google.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org",
    "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
    "rubiconproject.com", "pubmatic.com", "openx.net", "casalemedia.com",
    "smartadserver.com", "sharethrough.com", "indexww.com", "bidswitch.net",
    "33across.com", "teads.tv", "moatads.com", "adroll.com",
    "scorecardresearch.com", "quantserve.com", "chartbeat.com",
    "hotjar.com", "mouseflow.com", "fullstory.com", "clarity.ms",
    "mixpanel.com", "amplitude.com", "segment.com", "segment.io",
    "branch.io", "appsflyer.com", "adjust.com", "analytics.tiktok.com",
    "connect.facebook.net", "ads-twitter.com", "analytics.twitter.com",
  ]
}
