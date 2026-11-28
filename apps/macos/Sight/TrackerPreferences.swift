// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// Keeps host exceptions with their profile. The private session always starts protected.
@MainActor @Observable
final class TrackerPreferences {
  struct Policy: Codable {
    var enabled = true
    var exceptions: Set<String> = []
  }

  private let defaults: UserDefaults
  private var storageKey = ""
  private(set) var regular = Policy()
  var privateEnabled = true

  init(_ defaults: UserDefaults) {
    self.defaults = defaults
    load(profile: nil)
  }

  func load(profile: UUID?) {
    storageKey = "tracker-protection-" + (profile?.uuidString ?? "default")
    regular =
      defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Policy.self, from: $0) }
      ?? Policy()
    clearPrivate()
  }

  func clearPrivate() { privateEnabled = true }

  func updateRegular(_ change: (inout Policy) -> Void) {
    change(&regular)
    if let encoded = try? JSONEncoder().encode(regular) {
      defaults.set(encoded, forKey: storageKey)
    }
  }
}
