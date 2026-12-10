//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

import Testing
@testable @_spi(RegexBenchmark) @_spi(RegexBuilder) import _StringProcessing

/// Compares the optimized quantifier instruction against the generic
/// (unoptimized) matching path over subjects that stress ASCII fast paths.
@Suite(.serialized) struct QuantifierRunTests {
  static let patterns: [String] = [
    "a+", "a*", "a++", "a{2,3}", "a{0,2}", "a{2}", "(?i)a+", "\\r+", "\\n*",
    "[a-c]+", "[a-c]*+", "[^a]+", "[^a]*", "[a-z]{1,2}", "[^\\n]+", "(?i)[a-b]+",
    "\\w+", "\\w*", "\\w{2,4}", "\\d+", "\\s+", "\\S+", "\\h+", "\\v+", "\\R+", "\\R*",
    "\\D+", "\\W+", "\\R{2}", "\\R{1,2}",
    ".+", ".*", "(?s).+", "(?s).*", ".{2}", ".{1,3}", "(?s).{1,3}", ".++", "(?s).*+",
    "\\w+x", "[a-c]+b", ".*x", "(?s).+a", "\\s+b",
    "K+", ";+", "`+", "x+;",
  ]

  /// The unoptimized engine mishandles some possessive quantifiers, so
  /// they are compared against the equivalent atomic group.
  static func reference(for pattern: String) -> String {
    switch pattern {
    case "a++": return "(?>a+)"
    case "[a-c]*+": return "(?>[a-c]*)"
    case ".++": return "(?>.+)"
    case "(?s).*+": return "(?s)(?>.*)"
    default: return pattern
    }
  }

  static let tokens: [String] = [
    "a", "b", "c", "x", "1", " ", "\n", "\r\n", "\r", "\t", "_", "K", ";", "`",
    "\u{212A}", "\u{37E}", "\u{1FEF}", "é", "e\u{301}", "\u{301}", "a\u{301}",
    "\r\u{301}", "日", "\u{200D}", "\u{85}", "\u{2028}",
  ]

  static func subjects() -> [String] {
    var s: UInt64 = 0x1234_5678_9ABC_DEF1
    func next(_ n: Int) -> Int {
      s = s &* 6364136223846793005 &+ 1442695040888963407
      return Int((s >> 33) % UInt64(n))
    }
    var result: [String] = ["", "a", "\r", "\n", "\r\n", "\u{301}", "K", "\u{212A}", "\r\nab", "ab\r\nab", "\r\n\r\nab"]
    for _ in 0..<150 {
      var str = ""
      for _ in 0..<next(14) { str += tokens[next(tokens.count)] }
      result.append(str)
    }
    // ASCII-heavy runs with isolated hazards.
    for _ in 0..<150 {
      var str = ""
      for _ in 0..<(20 + next(40)) {
        str += next(12) == 0 ? tokens[next(tokens.count)] : ["a", "b", "x", "1", " "][next(5)]
      }
      result.append(str)
    }
    return result
  }

  @available(SwiftStdlib 5.7, *)
  @Test(arguments: [false, true])
  func optimizedAgreesWithUnoptimized(scalarSemantics: Bool) throws {
    let level: RegexSemanticLevel = scalarSemantics ? .unicodeScalar : .graphemeCluster
    let subjects = Self.subjects()
    for pattern in Self.patterns {
      #if DEBUG
      // In debug builds the quick and thorough builtin-class paths are
      // asserted to agree, which `\w` in scalar semantics does not satisfy.
      if scalarSemantics && ["\\w", "\\W", "\\d", "\\D", "\\s", "\\S", "\\h", "\\v", "\\R"].contains(where: pattern.contains) {
        continue
      }
      #endif
      let optimized = try Regex(pattern).matchingSemantics(level)
      var unoptimized = try Regex(Self.reference(for: pattern)).matchingSemantics(level)
      precondition(unoptimized._forceAction(.addOptions(.disableOptimizations)))

      func ranges(allOps: Bool, _ regex: Regex<AnyRegexOutput>, _ subject: Substring) -> [Range<String.Index>?] {
        var out: [Range<String.Index>?] = []
        if allOps { out = subject.matches(of: regex).map(\.range) }
        out.append(subject.firstMatch(of: regex).map(\.range))
        if allOps {
          out.append((try? regex.wholeMatch(in: subject)).map(\.range))
          out.append((try? regex.prefixMatch(in: subject)).map(\.range))
        }
        return out
      }

      for subject in subjects {
        // Slices start and end on character boundaries; the generic engine
        // traps when backtracking from a slice that starts inside a character.
        var slices: [(Substring, allOps: Bool)] = [(Substring(subject), true)]
        if subject.count > 1 {
          slices.append((subject.dropFirst(), true))
          slices.append((subject.dropLast(), true))
        }
        for (slice, allOps) in slices {
          let a = try ranges(allOps: allOps, optimized, slice)
          let b = try ranges(allOps: allOps, unoptimized, slice)
          #expect(
            a == b,
            """
            /\(pattern)/ \(level) on \(Array(slice.unicodeScalars).map { "U+" + String($0.value, radix: 16) })
            """)
        }
      }
    }
  }
}
