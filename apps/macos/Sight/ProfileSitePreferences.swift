// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation
import SightCore
import WebKit

/// Regular site settings and the compiled WebKit policy for windows presenting one profile.
@MainActor @Observable
final class ProfileSitePreferences {
  struct TrackerPolicy: Codable {
    var enabled = true
    var exceptions: Set<String> = []
  }

  private let defaults: UserDefaults
  private let profile: UUID?
  private let protection: TrackerProtection
  private let rulesDidChange: () -> Void
  private let searchEngineKey: String
  private(set) var searchEngine: SearchEngine
  private let trackerKey: String
  private let paletteKey: String
  private(set) var tracker: TrackerPolicy
  private(set) var paletteExceptions: Set<String>
  private(set) var rules: WKContentRuleList?
  private(set) var pendingRules: Task<Void, Never>?

  init(profile: UUID?, defaults: UserDefaults, protection: TrackerProtection,
       rulesDidChange: @escaping () -> Void) {
    self.profile = profile
    self.defaults = defaults
    self.protection = protection
    self.rulesDidChange = rulesDidChange
    let suffix = profile?.uuidString ?? "default"
    searchEngineKey = "search-engine-" + suffix
    searchEngine = defaults.string(forKey: searchEngineKey).flatMap(SearchEngine.init(rawValue:)) ?? .duckDuckGo
    trackerKey = "tracker-protection-" + suffix
    paletteKey = "palette-exceptions-" + suffix
    tracker = defaults.data(forKey: trackerKey).flatMap {
      try? JSONDecoder().decode(TrackerPolicy.self, from: $0)
    } ?? TrackerPolicy()
    paletteExceptions = Set(defaults.stringArray(forKey: paletteKey) ?? [])
  }

  func setSearchEngine(_ engine: SearchEngine) {
    searchEngine = engine
    defaults.set(engine.rawValue, forKey: searchEngineKey)
  }

  func setPaletteException(_ disabled: Bool, origin: String) {
    if disabled { paletteExceptions.insert(origin) } else { paletteExceptions.remove(origin) }
    defaults.set(paletteExceptions.sorted(), forKey: paletteKey)
  }

  func setProtectionEnabled(_ enabled: Bool) {
    tracker.enabled = enabled
    saveTrackerPolicy()
    rulesDidChange()
  }

  func setTrackerException(_ excepted: Bool, host: String) {
    if excepted { tracker.exceptions.insert(host) } else { tracker.exceptions.remove(host) }
    saveTrackerPolicy()
    compileRules()
  }

  func prepareRules() async {
    if rules == nil && pendingRules == nil { compileRules() }
    await waitForRules()
  }

  func waitForRules() async {
    while let job = pendingRules { await job.value }
  }

  private func saveTrackerPolicy() {
    if let data = try? JSONEncoder().encode(tracker) { defaults.set(data, forKey: trackerKey) }
  }

  private func compileRules() {
    pendingRules?.cancel()
    // Every attached regular page returns to the bundled list before compilation can suspend.
    rules = nil
    let hosts = tracker.exceptions
    pendingRules = Task {
      guard !Task.isCancelled else { return }
      let compiled = await protection.prepareRegular(profile: profile, excepting: hosts)
      guard !Task.isCancelled else { return }
      rules = compiled
      pendingRules = nil
      rulesDidChange()
    }
    rulesDidChange()
  }
}
