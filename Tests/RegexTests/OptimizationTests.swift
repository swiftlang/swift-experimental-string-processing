//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

import Testing
@testable @_spi(RegexBuilder) @_spi(RegexBenchmark) import _StringProcessing
@testable import _RegexParser

@Suite struct OptimizationTests {
  @available(macOS 26, *)
  @Test(arguments: [#/a/#, #/a+/#, #/(?:a+)/#, #/(?:a)+/#, #/(?m)a+/#, #/ab?c/#, #/(?:a+)+$/#, #/(?:(?:a+b)+b)/#])
  func requiredFirstAtom(pattern: Regex<Substring>) throws {
    let list = pattern.program.list
    let atom = list.requiredFirstAtom(allowOptionsChanges: true)
    #expect(atom?.literalCharacterValue == "a", "Missing first character atom in '\(pattern._literalPattern!)'")
  }
  
  @available(macOS 26, *)
  @Test(arguments: [#/a?/#, #/(?:a|b)/#, #/[a]/#, #/a?bc/#])
  func noRequiredFirstAtom(pattern: Regex<Substring>) throws {
    let list = pattern.program.list
    let atom = list.requiredFirstAtom(allowOptionsChanges: true)
    #expect(atom == nil, "Unexpected required first atom in '\(pattern._literalPattern!)'")
  }
  
  @available(macOS 26, *)
  @Test(arguments: [#/a+b/#, #/a*b/#, #/\w+\s/#, #/(?:a+b|b+a)/#, #/\d+a/#, #/a+A/#, #/(?:x|a+b)/#])
  func autoPossessify(pattern: Regex<Substring>) throws {
    var list = pattern.program.list
    list.autoPossessify()
    for node in list.nodes {
      switch node {
      case .quantification(_, let kind):
        #expect(
          kind.isExplicit && kind.quantificationKind?.ast == .possessive,
          "Expected possessification in '\(pattern._literalPattern!)'")
      default: break
      }
    }
  }

  @available(macOS 26, *)
  @Test(arguments: [
    #/a?/#, #/a+a/#, #/a+(?:b|c)/#, #/(?:a+|b+)/#, #/[a]/#, #/a?a/#,
    #/(?i)a+A/#, #/(?i:a+A)/#,  // case insensitivity when checking exclusion
    #/(?:(?:ab)+b)/#,           // single atom quantifications only
    #/(?:a*[ab])b/#,            // a component that rules out a required atom
  ])
  func noAutoPossessify(pattern: Regex<Substring>) throws {
    var list = pattern.program.list
    list.autoPossessify()
    for node in list.nodes {
      switch node {
      case .quantification(_, let kind):
        #expect(
          kind.quantificationKind?.ast != .possessive,
          "Unexpected possessification in '\(pattern._literalPattern!)'")
      default: break
      }
    }
  }

  /// The number of quantifications in `pattern` that auto-possessification
  /// converts to possessive, and the total number of quantifications.
  @available(macOS 26, *)
  func possessificationCounts(
    in pattern: String
  ) throws -> (possessive: Int, total: Int) {
    var list = try Regex(pattern).program.list
    list.autoPossessify()
    var possessive = 0
    var total = 0
    for node in list.nodes {
      guard case .quantification(_, let kind) = node else { continue }
      total += 1
      if kind.isExplicit && kind.quantificationKind?.ast == .possessive {
        possessive += 1
      }
    }
    return (possessive, total)
  }

  /// Auto-possessification walks a flat list of nodes, so a case that stops
  /// looking at a node's children has to leave the cursor past the whole
  /// subtree anyway. Losing track of it possessifies the wrong quantification,
  /// which drops matches, or stops the traversal short, which silently gives
  /// up the optimization.
  @available(macOS 26, *)
  @Test func partialAutoPossessify() throws {
    // pattern, expected possessive count, expected quantification count
    let expectations: [(String, Int, Int)] = [
      // Every quantification of a concatenation participates, not just the
      // first one.
      (#"a+b\d+c"#, 2, 2),
      (#"x*a+b"#, 2, 2),
      (#"\w+\s\d+a"#, 2, 2),
      // `\s?` is excluded by the following `b`, but `b{1,3}` isn't
      // possessifiable, because `\s?` is allowed to match nothing.
      (#"(b{1,3}\s?)b"#, 1, 2),
      // Same, one level down: only `\+*` is excluded by what follows it.
      (#"(?i)(?:a*\+*)A{2}"#, 1, 3),
      // Nothing is known about what has to match after `[ab]`, so `a*` can't
      // be possessified at any level.
      (#"(?:a*[ab])b"#, 0, 1),
      (#"(?:(?:a*[ab])x?)b"#, 1, 2),
    ]
    for (pattern, possessive, total) in expectations {
      let counts = try possessificationCounts(in: pattern)
      #expect(
        counts == (possessive, total),
        "Unexpected possessification in '\(pattern)'")
    }
  }

  @available(macOS 26, *)
  @Test(arguments: [
    #"(\w* {1})a"#, #"(\w* {2})a"#, #"(\w* {0} {1})a"#, #"(\w*)\s"#, #"((\w+)) b"#,
    #"(\w{1,} +)b"#, #"(?:\w* {1})a"#, #"\d{,1}\W"#,
  ])
  func autoPossessifyFirstQuantification(pattern: String) throws {
    // Valid possessification near skipped/zero-width nodes must still happen.
    var list = try Regex(pattern).program.list
    list.autoPossessify()
    let first = list.nodes.first {
      if case .quantification = $0 { return true } else { return false }
    }
    guard case .quantification(_, let kind)? = first else {
      Issue.record("No quantification in '\(pattern)'")
      return
    }
    #expect(kind.isExplicit && kind.quantificationKind?.ast == .possessive,
            "Expected possessification in '\(pattern)'")
  }

  @available(macOS 26, *)
  @Test(arguments: [#"(\w* {0})a"#, #"((\w* {0})){1}()a"#, #"(\w*)(?: {0})a"#,
    // `\s*` can be possessified, but an optional quantifier hides what follows `\w*`
    #"\w*(?:\s*)a"#,
  ])
  func noAutoPossessifyAcrossSkippedNode(pattern: String) throws {
    // The zero-width quantification doesn't hide the `a` that follows `\w*`.
    var list = try Regex(pattern).program.list
    list.autoPossessify()
    let first = list.nodes.first {
      if case .quantification = $0 { return true } else { return false }
    }
    guard case .quantification(_, let kind)? = first else {
      Issue.record("No quantification in '\(pattern)'")
      return
    }
    #expect(kind.quantificationKind?.ast != .possessive,
            "Unexpected possessification in '\(pattern)'")
  }

  @available(macOS 26, *)
  @Test func digitWordExclusionDependsOnOptions() throws {
    func firstIsPossessive(_ regex: Regex<AnyRegexOutput>) -> Bool {
      var list = regex.program.list
      list.autoPossessify()
      for case .quantification(_, let kind) in list.nodes {
        return kind.quantificationKind?.ast == .possessive
      }
      return false
    }
    // Digits are always word characters, so `\d?` can't give up input `\W` needs.
    #expect(firstIsPossessive(try Regex(#"\d?\W"#)))
    #expect(firstIsPossessive(try Regex(#"\d?\W"#).asciiOnlyDigits().asciiOnlyWordCharacters()))
    // Unless only `\w` is ASCII-only: then non-ASCII digits are `\W`.
    #expect(!firstIsPossessive(try Regex(#"\d?\W"#).asciiOnlyWordCharacters()))
  }
}

@Suite struct FirstBytePrefilterTests {
  typealias AsciiBitset = DSLTree.CustomCharacterClass.AsciiBitset

  @available(SwiftStdlib 5.7, *)
  private func set(_ pattern: String) throws -> AsciiBitset? {
    try Regex(pattern).program.list.firstBitSet(MatchingOptions())
  }
  
  private func members(_ s: AsciiBitset?) -> String {
    s.map { s in
      String(decoding: (0..<128).filter { s.matches(UInt8($0)) }.map { UInt8($0) },
             as: UTF8.self)
    } ?? ""
  }

  @available(SwiftStdlib 5.7, *)
  @Test func computesSet() throws {
    let cases: [(String, String)] = [
      (#"abc"#, "a"),
      (#"[xyz]foo"#, "xyz"),
      (#"(?i)abc"#, "Aa"),
      (#"(?i)[a-c]x"#, "ABCabc"),
      (#"foo|bar"#, "bf"),
      
      // Leading nullable element
      (#"a?bc"#, "ab"),
      (#"a*bc"#, "ab"),
      (#"a?b??c+d"#, "abc"),
      (#"(?:xy)?z"#, "xz"),
      
      // Leading assertion
      (#"\bword"#, "w"),
      (#"(?=.*q)abc"#, "a"),
      
      // Groups and captures
      (#"(?:(?:ab))"#, "a"),
      (#"(abc)"#, "a"),
    ]
    for (pattern, expected) in cases {
      let s = try #require(try set(pattern), "no set for '\(pattern)'")
      #expect(members(s) == String(expected.sorted()),
              "wrong set for '\(pattern)'")
    }
  }

  @available(SwiftStdlib 5.7, *)
  @Test func noSet() throws {
    let cases = [
      #"a*"#,          // can match empty
      #".foo"#,        // `.` is unconstrained
      #"\Dfoo"#,       // inverted class: 118 of 128 ASCII bytes
      #"(?:a|.)x"#,    // one branch is unconstrained
      #"\u{e9}abc"#,   // non-ASCII first character
      #"(?=abc)"#,     // zero-width overall
    ]
    for pattern in cases {
      #expect(try set(pattern) == nil, "unexpected set for '\(pattern)'")
    }
  }

  /// Builtin character classes contribute the ASCII bytes they can start
  /// with, which is what gives patterns like /\d{3}/ a prefilter.
  ///
  /// The set covers only the ASCII members even for a non-strict class that
  /// also matches non-ASCII scalars; the scan stops at the first non-ASCII
  /// byte and offers it as a candidate, so such a start is never skipped.
  /// `builtinClassPrefilterNeverSkipsAMatch` is the check that matters.
  @available(SwiftStdlib 5.7, *)
  @Test func builtinCharacterClassSets() throws {
    let cases: [(String, String)] = [
      (#"\d{3}"#, "0123456789"),
      (#"\dx"#, "0123456789"),
      (#"(?D)\d{3}"#, "0123456789"),  // strictness changes nothing here
      (#"\h+x"#, "\t "),
      // `\R` includes CR, since a CR-LF grapheme matches it.
      (#"\Rx"#, "\n\u{b}\u{c}\r"),
      (#"\vx"#, "\n\u{b}\u{c}\r"),
      (#"\s+x"#, "\t\n\u{b}\u{c}\r "),
      // A leading nullable class still unions with what follows.
      (#"\d*x"#, "0123456789x"),
      // `\w` is 63 of 128 ASCII bytes, just inside the selectivity threshold.
      (#"\wfoo"#, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz"),
    ]
    for (pattern, expected) in cases {
      let s = try #require(try set(pattern), "no set for '\(pattern)'")
      #expect(members(s) == String(expected.sorted()),
              "wrong set for '\(pattern)'")
    }
  }

  /// The prefilter is only sound if it never skips a position where a match
  /// could start. Compare against an unoptimized reference over subjects
  /// chosen to stress every way an ASCII start byte can be reached.
  @available(SwiftStdlib 5.7, *)
  @Test func builtinClassPrefilterNeverSkipsAMatch() throws {
    let patterns = [
      #"\d{3}"#, #"\d+"#, #"\dx"#, #"\w+;"#, #"\s+\d"#, #"\h+x"#,
      #"\R"#, #"\v+"#, #"(?D)\d{2}"#, #"(?S)\s\d"#, #"\d*;"#,
      #"(?:\d|x)y"#, #"\b\d{2}\b"#,
    ]
    let subjects = [
      "", "5", "55", "555", "abc 123 def", "no digits here at all",
      // Non-ASCII numerics and letters: matched by a non-strict class, so the
      // scan must stop at them rather than striding past.
      "aaaa\u{0663}\u{0664}\u{0665}bbbb",
      "aaaa\u{FF11}\u{FF12}\u{FF13}bbbb",
      "\u{4E00}\u{4E8C}\u{4E09}",
      // Decomposed text, CR-LF, and a long ASCII run before the hit, which is
      // what a bulk/SIMD scan would stride over.
      "cafe\u{301} 123",
      "a\r\nb", "\r\n\r\n", "x\r\n5",
      String(repeating: "x", count: 200) + "123",
      String(repeating: " ", count: 200) + "\u{0663}",
      String(repeating: "x", count: 100) + "\u{a0}" + String(repeating: "y", count: 10),
      "\u{1F600}5", "5\u{301}",
    ]
    for pattern in patterns {
      for level in [RegexSemanticLevel.graphemeCluster, .unicodeScalar] {
        // FIXME: `\w`'s thorough matcher under scalar semantics tests only
        // `isAlphabetic`, so it rejects ASCII digits and `_` that its quick
        // matcher accepts. Any subject here containing an ASCII digit trips
        // the resulting quick-vs-thorough assertion in `matchBuiltinCC`. That
        // is a pre-existing bug unrelated to the prefilter (it reproduces with
        // optimizations disabled), already fixed on
        // fix/word-builtin-unicode-scalar-semantics; skip until that lands.
        if level == .unicodeScalar, pattern.contains(#"\w"#) { continue }

        let optimized = try Regex(pattern).matchingSemantics(level)
        var reference = try Regex(pattern).matchingSemantics(level)
        // Hoisted: `#expect` cannot call a mutating member on its operand.
        let disabled = reference._forceAction(.addOptions(.disableOptimizations))
        #expect(disabled)
        for subject in subjects {
          let got = subject.firstMatch(of: optimized)?.range
          let want = subject.firstMatch(of: reference)?.range
          #expect(
            got == want,
            """
            /\(pattern)/ at \(level == .unicodeScalar ? "scalar" : "grapheme")             semantics on \(subject.debugDescription): prefilter found             \(String(describing: got)), reference found \(String(describing: want))
            """)
          // Also check every match, not just the first, since the prefilter
          // runs again after each one.
          #expect(
            subject.matches(of: optimized).map(\.range)
              == subject.matches(of: reference).map(\.range),
            "/\(pattern)/ all-matches mismatch on \(subject.debugDescription)")
        }
      }
    }
  }

  @available(SwiftStdlib 5.7, *)
  @Test func overBroadSetIsRejected() throws {
    #expect(try set(#"[a-zA-Z0-9.]x"#) != nil)
    #expect(try set(#"[a-zA-Z0-9._]x"#) == nil) // too many!
  }

  // MARK: Non-ASCII scalars that match an ASCII character

  @available(SwiftStdlib 5.7, *)
  @Test func canonicalEquivalentsAreNotSkipped() throws {
    for (ascii, scalar) in CanonicalEquivalenceTests.asciiEquivalentScalars {
      let set = AsciiBitset(UInt8(ascii: ascii), false, false)
      // Long enough that a bulk search would stride well past the scalar.
      let subject = String(repeating: "x", count: 100) + String(scalar) + "yy"
      let target = subject.unicodeScalars.firstIndex(of: scalar)!

      // The prefilter should stop at the scalar when in grapheme cluster mode,
      // but otherwise continue to the end.
      for isGraphemeSemantic in [true, false] {
        let found = subject._nextPossibleMatchStart(
          of: set,
          low: subject.startIndex,
          high: subject.endIndex,
          isGraphemeSemantic: isGraphemeSemantic)
        #expect(
          isGraphemeSemantic == (found <= target),
          """
          scan skipped past U+\(String(scalar.value, radix: 16, uppercase: true)), \
          which matches '\(ascii)' (grapheme semantics: \(isGraphemeSemantic))
          """)
      }
    }
  }

  /// An ASCII byte that follows a Prepend scalar is part of the same character,
  /// so a match can't start there under grapheme semantics.
  @available(macOS 26, *)
  @Test(arguments: [
    "\u{600}", "\u{601}", "\u{6DD}", "\u{70F}", "\u{8E2}", "\u{110BD}", "\u{110CD}",
  ])
  func prefilterNeverStartsInsideCharacter(prepend: String) throws {
    for pattern in ["a", "abc", "a+", "(ab)+", "(?:)a"] {
      let regex = try Regex(pattern)
      let scalarRegex = regex.matchingSemantics(.unicodeScalar)

      let fused = "\(prepend)abc"
      #expect(try regex.firstMatch(in: fused) == nil, "/\(pattern)/ in \(fused.debugDescription)")
      #expect(try scalarRegex.firstMatch(in: fused) != nil, "/\(pattern)/ in \(fused.debugDescription) (scalars)")

      // Only the second `abc` begins a character.
      let later = "\(prepend)abc abc"
      let match = try #require(try regex.firstMatch(in: later), "/\(pattern)/ in \(later.debugDescription)")
      #expect(match.range.lowerBound == later.index(later.startIndex, offsetBy: 4))
    }
  }
}
