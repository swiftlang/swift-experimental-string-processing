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
@testable import _RegexParser

@_spi(_Unicode)
import Swift

/// Checks the ASCII fast paths for word boundaries and line anchors against
/// the general implementations.
@Suite struct ASCIIAssertionTests {
  /// Characters that exercise every ASCII word-break class, the ASCII
  /// characters with non-ASCII canonical equivalents, and adversarial
  /// non-ASCII neighbors.
  static let asciiAlphabet: [String] = [
    "a", "Z", "K", "5", "_", ":", ".", "'", ",", ";", " ", "\n", "\r",
    "\u{0B}", "\u{0C}", "\t", "\"", "-", "`", "(", "\u{7F}", "\u{0}",
  ]
  static let mixedAlphabet: [String] = [
    "a", "5", ".", "'", ",", " ", "\n", "\r", "_", ":",
    "\u{E9}", "\u{301}", "\u{37E}", "\u{212A}", "\u{1FEF}", "\u{200D}",
    "\u{5D0}", "\u{600}", "\u{D4E}", "\u{85}", "\u{2028}", "\u{1F1FA}",
  ]

  /// Word boundaries of `s` as computed by segmenting from `lowerBound`,
  /// using the standard library word break algorithm.
  @available(SwiftStdlib 5.7, *)
  static func referenceWordBoundaries(
    _ s: String, from lowerBound: String.Index
  ) -> Set<String.Index> {
    var result: Set<String.Index> = []
    var j = lowerBound
    while j < s.endIndex {
      result.insert(j)
      j = s._wordIndex(after: j)
    }
    result.insert(s.endIndex)
    return result
  }

  /// Returns an array of strings of every permutation of the letters in `alphabet`
  /// of length `count`.
  static func subjects(
    over alphabet: [String], withCount count: Int
  ) -> [String] {
    var result: [String] = [""]
    for _ in 0..<count {
      result = result.flatMap { prefix in alphabet.map { prefix + $0 } }
    }
    return result
  }

  @available(SwiftStdlib 5.7, *)
  func checkQuickWordBoundary(_ subject: String) {
    let scalars = subject.unicodeScalars
    let starts = [subject.startIndex] +
      (scalars.indices.dropFirst().prefix(1))
    for lb in starts {
      let reference = Self.referenceWordBoundaries(subject, from: lb)
      var i = lb
      while i < subject.endIndex {
        defer { scalars.formIndex(after: &i) }
        guard i != lb else { continue }
        if let quick = subject._quickASCIIWordBoundary(at: i, lowerBound: lb) {
          #expect(
            quick == reference.contains(i),
            "\(subject.debugDescription) at \(subject.utf8.distance(from: subject.startIndex, to: i)) from \(subject.utf8.distance(from: subject.startIndex, to: lb))")
        }
      }
    }
  }

  @available(SwiftStdlib 5.7, *)
  @Test func quickWordBoundaryAgreesWithSegmentation() {
    for subject in Self.subjects(over: Self.asciiAlphabet, withCount: 4) {
      checkQuickWordBoundary(subject)
    }
    for subject in Self.subjects(over: Self.mixedAlphabet, withCount: 3) {
      checkQuickWordBoundary(subject)
    }
  }

  /// Every ASCII pair around a boundary, with representative context on both
  /// sides.
  @available(SwiftStdlib 5.7, *)
  @Test func quickWordBoundaryAllASCIIPairs() {
    let context = ["a", "7", " ", ".", ",", "\n"]
    var failures: [String] = []
    for before in context {
      for p in UnicodeScalar.allASCII {
        for n in UnicodeScalar.allASCII  {
          for after in context {
            let subject = "\(before)\(p)\(n)\(after)"
            for (offset, lb) in [(2, 0), (2, 1)] {
              let start = subject.utf8.index(subject.startIndex, offsetBy: lb)
              let i = subject.utf8.index(subject.startIndex, offsetBy: offset)
              if let quick = subject._quickASCIIWordBoundary(
                at: i, lowerBound: start) {
                let ref = Self.referenceWordBoundaries(subject, from: start)
                if quick != ref.contains(i) {
                  failures.append("\(subject.debugDescription) from \(lb)")
                }
              }
            }
          }
        }
      }
    }
    #expect(failures.isEmpty, "\(failures.prefix(10))")
  }

  @Test func asciiWordClassesAgreeWithCharacterProperties() {
    for scalar in UnicodeScalar.allASCII {
      let byte = UInt8(scalar.value)
      let c = Character(scalar)
      #expect(byte._asciiIsWord == c.isWordCharacter)
      #expect(byte._asciiIsVerticalWhitespace == c.isNewline)
      #expect(
        byte._asciiIsWord
          == (scalar.properties.isAlphabetic
              || scalar.properties.numericType != nil
              || scalar == "_"))
    }
  }

  // MARK: Engine-level differential tests

  /// All scalar-aligned positions of `subject` within `bounds`, for regexes
  /// matching zero-width assertions.
  private func positions(
    of pattern: String,
    in subject: Substring,
    scalarSemantics: Bool,
    simple: Bool = false
  ) throws -> Set<String.Index> {
    var regex = try Regex(pattern)
    if scalarSemantics { regex = regex.matchingSemantics(.unicodeScalar) }
    if simple { regex = regex.wordBoundaryKind(.simple) }
    return Set(subject.matches(of: regex).map { $0.range.lowerBound })
  }

  private func referenceSimpleBoundary(
    _ s: String,
    in bounds: Range<String.Index>,
    at i: String.Index,
    scalarSemantics: Bool
  ) -> Bool {
    func matchesWord(at i: String.Index) -> Bool {
      // Under grapheme semantics, a character is a word character if its first
      // scalar is.
      s.unicodeScalars[i].isWordScalar
    }
    if bounds.isEmpty { return false }
    if i == bounds.lowerBound { return matchesWord(at: i) }
    let prev = scalarSemantics
      ? s.unicodeScalars.index(before: i) : s.index(before: i)
    if i == bounds.upperBound { return matchesWord(at: prev) }
    return matchesWord(at: prev) != matchesWord(at: i)
  }

  private func referenceLineStart(
    _ s: String,
    in bounds: Range<String.Index>,
    at i: String.Index,
    scalarSemantics: Bool
  ) -> Bool {
    if i == bounds.lowerBound { return true }
    return scalarSemantics
      ? s.unicodeScalars[s.unicodeScalars.index(before: i)].isNewline
      : s[s.index(before: i)].isNewline
  }

  private func referenceLineEnd(
    _ s: String,
    in bounds: Range<String.Index>,
    at i: String.Index,
    scalarSemantics: Bool
  ) -> Bool {
    if i == bounds.upperBound { return true }
    return scalarSemantics
      ? s.unicodeScalars[i].isNewline
      : s[i].isNewline
  }

  private func checkAssertions(
    _ base: String, _ bounds: Range<String.Index>
  ) throws {
    let sub = Substring(base.unicodeScalars[bounds])
    let charAligned = base.indices.contains(bounds.lowerBound)
      && (bounds.upperBound == base.endIndex || base.indices.contains(bounds.upperBound))
    for scalarSemantics in [false, true] {
      if !scalarSemantics && !charAligned { continue }
      let visited: [String.Index] = scalarSemantics
        ? Array(base.unicodeScalars[bounds].indices) + [bounds.upperBound]
        : Array(sub.indices) + [bounds.upperBound]
      let ok = visited.filter { $0 >= bounds.lowerBound && $0 <= bounds.upperBound }

      let simple = try positions(
        of: #"\b"#, in: sub, scalarSemantics: scalarSemantics, simple: true)
      let notSimple = try positions(
        of: #"\B"#, in: sub, scalarSemantics: scalarSemantics, simple: true)
      let lineStart = try positions(
        of: #"(?m)^"#, in: sub, scalarSemantics: scalarSemantics)
      let lineEnd = try positions(
        of: #"(?m)$"#, in: sub, scalarSemantics: scalarSemantics)
      var wordStarts: Set<String.Index> = []
      var notWord: Set<String.Index> = []
      var wordReference: Set<String.Index> = []
      if #available(SwiftStdlib 5.7, *) {
        wordReference = Self.referenceWordBoundaries(base, from: bounds.lowerBound)
      }
      if #available(SwiftStdlib 5.7, *) {
        wordStarts = try positions(
          of: #"\b"#, in: sub, scalarSemantics: scalarSemantics)
        notWord = try positions(
          of: #"\B"#, in: sub, scalarSemantics: scalarSemantics)
      }

      for i in ok {
        // Positions that aren't character-aligned are only visited in
        // scalar semantics.
        let aligned = scalarSemantics || i == bounds.upperBound
          || sub.indices.contains(i)
        guard aligned else { continue }

        let expectSimple = referenceSimpleBoundary(
          base, in: bounds, at: i, scalarSemantics: scalarSemantics)
        #expect(simple.contains(i) == expectSimple,
                "\\b simple \(base.debugDescription) \(bounds) \(i) scalar=\(scalarSemantics)")
        #expect(notSimple.contains(i) == !expectSimple,
                "\\B simple \(base.debugDescription) \(i) scalar=\(scalarSemantics)")
        #expect(
          lineStart.contains(i) == referenceLineStart(
            base, in: bounds, at: i, scalarSemantics: scalarSemantics),
          "^ \(base.debugDescription) \(i) scalar=\(scalarSemantics)")
        #expect(
          lineEnd.contains(i) == referenceLineEnd(
            base, in: bounds, at: i, scalarSemantics: scalarSemantics),
          "$ \(base.debugDescription) \(i) scalar=\(scalarSemantics)")
        if #available(SwiftStdlib 5.7, *) {
          let expectWord = bounds.isEmpty
            ? true
            : (i == bounds.lowerBound || i == bounds.upperBound
               || wordReference.contains(i))
          #expect(wordStarts.contains(i) == expectWord,
                  "\\b \(base.debugDescription) \(bounds) \(i) scalar=\(scalarSemantics)")
          #expect(notWord.contains(i) == !expectWord,
                  "\\B \(base.debugDescription) \(bounds) \(i) scalar=\(scalarSemantics)")
        }
      }
    }
  }

  @Test func assertionsAgreeWithGeneralPath() throws {
    let generatedSubjects = Self.subjects(
      over: ["a", " ", "\n", "\r", ".", "\u{301}", "\u{E9}", "\u{600}"],
      withCount: 3)
    let subjects = [
      "", "a", "\n", "\r\n", "a\r\nb", "ab cd\nef\r\ngh\rij\u{0B}k\u{0C}l",
      "e\u{301}x e\u{301}", "a\u{301}\u{301}", "\u{600}a b", "\u{D4E}a\u{D4E} b",
      "don't 1,234.5 a.b a:b a;b x_y _ foo-bar", "\u{37E}a;b\u{37E}",
      "K\u{212A}K `\u{1FEF}` ;\u{37E}", "caf\u{E9} caf\u{E9}.com \u{E9}.\u{E9}",
      "\u{85}x\u{2028}y\u{2029}z", "a\u{200D}b \u{1F1FA}\u{1F1F8}a",
    ] + generatedSubjects

    for s in subjects {
      guard s.unicodeScalars.count <= 8 else {
        try checkAssertions(s, s.startIndex..<s.endIndex)
        continue
      }

      // Exhaustively check smaller strings.
      let scalarIndices = Array(s.unicodeScalars.indices) + [s.endIndex]
      for lb in scalarIndices {
        for ub in scalarIndices where ub >= lb {
          try checkAssertions(s, lb..<ub)
        }
      }
    }
  }

  /// Long, mostly-ASCII text with scattered non-ASCII scalars, so that the
  /// general word-boundary path is exercised from restart points in the
  /// middle of the subject.
  /// `isOnWordBoundary` keeps a cache of boundaries across calls, which it
  /// extends, rebuilds or joins depending on where the queries land. Queries
  /// in any order must agree with segmenting from the start of the range.
  @available(SwiftStdlib 5.7, *)
  @Test func wordBoundaryCacheAgreesWithSegmentationInAnyOrder() {
    struct SplitMix64: RandomNumberGenerator {
      var state: UInt64
      mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
      }
    }
    let tokens = [
      "foo", "bar", "x1", "42", "a.b", "it's", "1,234", "a_b", ":", ".", ",",
      " ", " ", "  ", "\n", "\r\n", "\u{E9}", "\u{E9}\u{E9}", "\u{301}",
      "\u{5D0}\u{5D1}", "\u{4E2D}\u{6587}", "\u{442}\u{435}\u{441}\u{442}",
      "\u{37E}", "\u{212A}", "\u{600}",
    ]
    for seed in 0..<80 {
      var rng = SplitMix64(state: UInt64(seed))
      var subject = ""
      let target = [200, 600, 1500, 4000][seed % 4]
      while subject.utf8.count < target {
        // Occasionally a long run with no break points, to exercise the
        // scan limit of the restart search.
        if Int.random(in: 0..<40, using: &rng) == 0 {
          subject += String(repeating: "ab", count: 40 + seed % 90)
          if seed % 2 == 0 { subject += "\u{E9}" }
        } else {
          subject += tokens.randomElement(using: &rng)!
        }
      }
      let indices = Array(subject.indices) + [subject.endIndex]
      let boundsList = [
        subject.startIndex..<subject.endIndex,
        indices[indices.count / 5]..<indices[indices.count * 4 / 5],
      ]
      for bounds in boundsList {
        let reference = Self.referenceWordBoundaries(
          subject, from: bounds.lowerBound)
        var cache: Set<String.Index>? = nil
        var cachedRange: Range<String.Index>? = nil
        let candidates = indices.filter { bounds.contains($0) }
        var position = candidates.count / 2
        for step in 0..<600 {
          switch Int.random(in: 0..<10, using: &rng) {
          case 0...3:
            position = Int.random(in: 0..<candidates.count, using: &rng)
          case 4...6:
            position = max(0, min(candidates.count - 1,
              position + Int.random(in: -40...40, using: &rng)))
          default:
            position = min(candidates.count - 1,
              position + Int.random(in: 0...3, using: &rng))
          }
          let i = candidates[position]
          let expected = i == bounds.lowerBound || i == bounds.upperBound
            || reference.contains(i)
          let found = subject.isOnWordBoundary(
            at: i, in: bounds, using: &cache, cachedRange: &cachedRange)
          #expect(found == expected,
            "seed \(seed) step \(step) offset \(subject.utf8.distance(from: subject.startIndex, to: i)) in \(bounds)")
        }
      }
    }
  }

  @available(SwiftStdlib 5.7, *)
  @Test func wordBoundariesInLongMixedText() throws {
    struct LCG: RandomNumberGenerator {
      var state: UInt64
      mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
      }
    }

    let ascii = [
      "foo", "bar", "x1", "42", "a.b", "it's", "1,234", "a_b", ":", ".", ",", ";",
      "'", "\"", "-", "(", ")", "\n", "\r\n", "\r", " ", " ", " ", "  ",
    ]
    let other = [
      "\u{E9}", "\u{301}", "\u{37E}", "\u{212A}", "\u{1FEF}", "\u{200D}",
      "\u{5D0}", "\u{600}", "\u{85}", "\u{1F1FA}\u{1F1F8}", "\u{4E2D}\u{6587}",
      "\u{1F600}", "\u{3042}", "\u{30A2}",
    ]
    for seed in 0..<40 {
      var rng = LCG(state: UInt64(seed) &+ 99)
      let nonASCIIRate = [0, 2, 10, 40, 200].randomElement(using: &rng)!
      var subject = ""
      while subject.utf8.count < 1500 {
        if nonASCIIRate > 0, Int.random(in: 0..<nonASCIIRate, using: &rng) == 0 {
          subject += other.randomElement(using: &rng)!
        } else {
          subject += ascii.randomElement(using: &rng)!
        }
      }

      let scalars = Array(subject.unicodeScalars.indices)
      let boundsList: [Range<String.Index>] = [
        subject.startIndex..<subject.endIndex,
        scalars[300]..<scalars[scalars.count - 100],
        scalars[777]..<scalars[778],
      ]
      for bounds in boundsList {
        let reference = Self.referenceWordBoundaries(
          subject, from: bounds.lowerBound)
        let sub = Substring(subject.unicodeScalars[bounds])
        let charAligned = subject.indices.contains(bounds.lowerBound)
          && (bounds.upperBound == subject.endIndex
              || subject.indices.contains(bounds.upperBound))
        for scalarSemantics in [false, true] {
          if !scalarSemantics && !charAligned { continue }
          var regex = try Regex(#"\b"#)
          if scalarSemantics { regex = regex.matchingSemantics(.unicodeScalar) }
          let found = Set(sub.matches(of: regex).map { $0.range.lowerBound })
          let candidates: [String.Index] = scalarSemantics
            ? Array(subject.unicodeScalars[bounds].indices) : Array(sub.indices)
          var expected: Set<String.Index> = []
          for i in candidates + [bounds.upperBound] {
            if i == bounds.lowerBound || i == bounds.upperBound
                || reference.contains(i) {
              expected.insert(i)
            }
          }
          #expect(found == expected,
                  "seed \(seed) \(bounds) scalar=\(scalarSemantics)")
        }
      }
    }
  }
}
