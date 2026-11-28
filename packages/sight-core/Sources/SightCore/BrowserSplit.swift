// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Two to four live tabs presented side by side in one Space and browsing mode.
public struct BrowserSplit: Equatable, Sendable {
  /// The maximum number of panes in a horizontal split.
  public static let maximumCount = 4
  /// The first pane's supported width in a two-pane split.
  public static let fractionRange = 0.2...0.8
  /// IDs in left-to-right presentation order, independent of workspace tab order.
  public private(set) var tabs: [UUID]
  /// Pane shares in tab order, as fractions of the width available after dividers.
  public private(set) var sizes: [Double]

  /// The leftmost tab.
  public var left: UUID { tabs[0] }
  /// The rightmost tab.
  public var right: UUID { tabs[tabs.count - 1] }
  /// The leftmost pane's width share.
  public var fraction: Double { sizes[0] }

  /// Smallest width share per pane: a fifth for a pair and a tenth for three or four.
  public static func minimumFraction(for count: Int) -> Double {
    count == 2 ? fractionRange.lowerBound : 0.1
  }

  /// Returns whether the split presents this tab.
  public func contains(_ id: UUID) -> Bool { tabs.contains(id) }

  init(left: UUID, right: UUID, fraction: Double = 0.5) {
    tabs = [left, right]
    sizes = Self.pairSizes(first: fraction)
  }

  private static func pairSizes(first: Double) -> [Double] {
    let width = min(fractionRange.upperBound, max(fractionRange.lowerBound, first))
    return [width, 1 - width]
  }

  init(tabs: [UUID], sizes: [Double]) {
    self.tabs = tabs
    self.sizes = Self.normalized(sizes)
  }

  mutating func insert(_ id: UUID, at index: Int) {
    tabs.insert(id, at: index)
    sizes = Array(repeating: 1 / Double(tabs.count), count: tabs.count)
  }

  mutating func move(_ id: UUID, to index: Int) -> Bool {
    guard let from = tabs.firstIndex(of: id), tabs.indices.contains(index), from != index else {
      return false
    }
    tabs.insert(tabs.remove(at: from), at: index)
    sizes.insert(sizes.remove(at: from), at: index)
    if tabs.count == 2 { sizes = Self.pairSizes(first: sizes[0]) }
    return true
  }

  mutating func remove(at index: Int) {
    tabs.remove(at: index)
    sizes.remove(at: index)
    sizes = Self.normalized(sizes)
  }

  mutating func resize(after id: UUID, to fraction: Double) -> Bool {
    guard fraction.isFinite, let index = tabs.firstIndex(of: id), index + 1 < tabs.count else {
      return false
    }
    let combined = sizes[index] + sizes[index + 1]
    let minimum = Self.minimumFraction(for: tabs.count)
    let width = max(minimum, min(combined - minimum, fraction))
    guard width != sizes[index] else { return false }
    sizes[index] = width
    sizes[index + 1] = combined - width
    return true
  }

  /// Preserve valid stored shares exactly. For other finite inputs, divide by the largest
  /// weight first to avoid overflow, then redistribute any shortfall from panes above the floor.
  private static func normalized(_ weights: [Double]) -> [Double] {
    let minimum = minimumFraction(for: weights.count)
    if weights.allSatisfy({ $0 >= minimum - 1e-15 && $0 <= 1 }),
      abs(weights.reduce(0, +) - 1) < 1e-15
    {
      return weights
    }
    guard let scale = weights.max(), scale > 0 else {
      return Array(repeating: 1 / Double(weights.count), count: weights.count)
    }
    let scaled = weights.map { max(0, $0) / scale }
    let total = scaled.reduce(0, +)
    let shares = scaled.map { $0 / total }
    if weights.count == 2 { return pairSizes(first: shares[0]) }
    let shortfall = shares.reduce(0) { $0 + max(0, minimum - $1) }
    guard shortfall > 0 else { return shares }
    let spare = shares.reduce(0) { $0 + max(0, $1 - minimum) }
    return shares.map { max(minimum, $0 - max(0, $0 - minimum) / spare * shortfall) }
  }
}
