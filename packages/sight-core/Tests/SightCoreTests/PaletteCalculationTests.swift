// SPDX-License-Identifier: MPL-2.0
import Testing

@testable import SightCore

@Test(arguments: [
  ("2+3*4", "14"),
  ("(2 + 3) × 4", "20"),
  ("  8 ÷ (−2)  ", "-4"),
  ("2 * -3 + +4", "-2"),
  ("8 - 3 - 2", "3"),
  ("=64/4/2", "8"),
  ("8 / 2", "4"),
  ("0.1+.2", "0.3"),
  ("0.1+0.2-0.3", "0"),
  ("=1/3", "0.333333333333"),
  ("=-0", "0"),
  ("1E+5*2e-5", "2"),
  ("=1e2", "100"),
])
func paletteCalculatesArithmetic(_ query: String, _ result: String) {
  #expect(PaletteCalculation.result(for: query) == result)
}

@Test(arguments: [
  "", "42", "+42", "2026-11-29", "24/7", "127.0.0.1", "https://example.test/2+2",
  "price 2+2", "2 ^ 3", "=", "=1..2", "=1,5+2", "2+", "=4/0", "=1/(1-1)", "((2+3)", "2+3)",
  "2(3+4)", "1e+5", "=1e", "=1e+", "=1e + 2", "=1e-999",
  String(repeating: "1", count: 129) + "+1",
])
func paletteLeavesOtherQueriesAndInvalidCalculationsAlone(_ query: String) {
  #expect(PaletteCalculation.result(for: query) == nil)
}

@Test func paletteReusesCopiedScientificNotation() throws {
  let result = try #require(PaletteCalculation.result(for: "=1/100000"))
  #expect(result.lowercased().contains("e"))
  #expect(PaletteCalculation.result(for: "=\(result)*100000") == "1")
}
