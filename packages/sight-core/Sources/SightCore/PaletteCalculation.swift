// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Evaluates short arithmetic expressions locally for the command palette.
public enum PaletteCalculation {
  /// Returns a copyable result rounded to 12 significant digits. Start with `=` to opt in
  /// explicitly. Decimal literals can include scientific notation. Bare arithmetic must
  /// include a distinctive operator or a spaced minus or slash so dates, fractions used as
  /// search terms, and bare numbers keep their usual meaning.
  public static func result(for query: String) -> String? {
    guard query.utf8.count <= 128 else { return nil }
    var expression = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let explicit = expression.first == "="
    if explicit { expression.removeFirst() }
    let distinctive =
      expression.contains { "+*×÷−".contains($0) }
      || expression.range(of: #"[ \t][-/][ \t]"#, options: .regularExpression) != nil
    guard explicit || distinctive else { return nil }

    var parser = Parser(characters: Array(expression))
    guard let value = parser.sum(), parser.next == nil, value.isFinite,
      explicit || parser.hasBinaryOperator
    else { return nil }
    return value == 0
      ? "0"
      : String(
        format: "%.12g", locale: Locale(identifier: "en_US_POSIX"),
        NSDecimalNumber(decimal: value).doubleValue)
  }

  private struct Parser {
    let characters: [Character]
    private var offset = 0
    private(set) var hasBinaryOperator = false

    init(characters: [Character]) { self.characters = characters }

    var next: Character? {
      mutating get {
        while offset < characters.count, characters[offset] == " " || characters[offset] == "\t" {
          offset += 1
        }
        return offset < characters.count ? characters[offset] : nil
      }
    }

    mutating func sum() -> Decimal? {
      guard var value = product() else { return nil }
      while let symbol = next, "+-−".contains(symbol) {
        offset += 1
        hasBinaryOperator = true
        guard let operand = product() else { return nil }
        value = symbol == "+" ? value + operand : value - operand
      }
      return value
    }

    private mutating func product() -> Decimal? {
      guard var value = factor() else { return nil }
      while let symbol = next, "*×/÷".contains(symbol) {
        offset += 1
        hasBinaryOperator = true
        let divides = symbol == "/" || symbol == "÷"
        guard let operand = factor(), !divides || operand != 0 else { return nil }
        value = divides ? value / operand : value * operand
      }
      return value
    }

    private mutating func factor() -> Decimal? {
      switch next {
      case "+":
        offset += 1
        return factor()
      case "-", "−":
        offset += 1
        return factor().map { -$0 }
      case "(":
        offset += 1
        guard let value = sum(), next == ")" else { return nil }
        offset += 1
        return value
      default:
        let start = offset
        while offset < characters.count, characters[offset].isASCIIDecimalDigit { offset += 1 }
        var digitCount = offset - start
        if offset < characters.count, characters[offset] == "." {
          offset += 1
          let fractionStart = offset
          while offset < characters.count, characters[offset].isASCIIDecimalDigit { offset += 1 }
          digitCount += offset - fractionStart
        }
        guard digitCount > 0 else { return nil }
        if offset < characters.count, "eE".contains(characters[offset]) {
          offset += 1
          if offset < characters.count, "+-".contains(characters[offset]) { offset += 1 }
          let exponentStart = offset
          while offset < characters.count, characters[offset].isASCIIDecimalDigit { offset += 1 }
          guard offset > exponentStart else { return nil }
        }
        return Decimal(
          string: String(characters[start..<offset]), locale: Locale(identifier: "en_US_POSIX"))
      }
    }
  }
}

extension Character {
  fileprivate var isASCIIDecimalDigit: Bool { "0123456789".contains(self) }
}
