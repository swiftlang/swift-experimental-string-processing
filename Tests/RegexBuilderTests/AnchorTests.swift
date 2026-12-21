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

import XCTest
import RegexBuilder

@available(SwiftStdlib 5.7, *)
final class AnchorTests: XCTestCase {
  func testInvertedAnchors() {
    func check(
      _ anchor: Anchor, _ prefix: String, _ suffix: String, _ expected: Bool,
      line: UInt = #line
    ) {
      func matches(_ position: Anchor) -> Bool {
        (prefix + suffix).wholeMatch(of: Regex {
          prefix
          position
          suffix
        }) != nil
      }
      XCTAssertEqual(matches(anchor), expected, line: line)
      XCTAssertEqual(matches(anchor.inverted), !expected, line: line)
      XCTAssertEqual(matches(anchor.inverted.inverted), expected, line: line)
    }

    check(.startOfSubject, "", "東京", true)
    check(.startOfSubject, "新", "東京", false)
    check(.endOfSubject, "東京", "", true)
    check(.endOfSubject, "東京", "\n", false)
    check(.endOfSubjectBeforeNewline, "東京", "\n", true)
    check(.endOfSubjectBeforeNewline, "東京", "\n駅", false)
    check(.firstMatchingPositionInSubject, "", "ab", true)
    check(.firstMatchingPositionInSubject, "a", "b", false)
    check(.startOfLine, "a\n", "b", true)
    check(.startOfLine, "a", "b", false)
    check(.endOfLine, "a", "\nb", true)
    check(.endOfLine, "a", "b", false)
    check(.startOfSubject, "", "", true)
    check(.endOfSubject, "", "", true)
    check(.endOfSubjectBeforeNewline, "a", "\r\n", true)
    check(.endOfSubjectBeforeNewline, "a", "\n\n", false)
    check(.startOfLine, "a\r\n", "b", true)
    check(.endOfLine, "a", "\r\nb", true)
    check(.wordBoundary, "a", " b", true)
    check(.wordBoundary, "a", "b", false)
    check(.textSegmentBoundary, "a", "b", true)

    let insideCluster = Regex {
      "e"
      Anchor.textSegmentBoundary.inverted
      "\u{301}"
    }.matchingSemantics(.unicodeScalar)
    XCTAssertNotNil("e\u{301}".wholeMatch(of: insideCluster))
  }

  func testInvertedStartOfSubjectOnSubstring() throws {
    let input = "abc".dropFirst()
    let match = try XCTUnwrap(input.firstMatch(of: Anchor.startOfSubject.inverted))
    XCTAssertEqual(match.range.lowerBound, input.index(after: input.startIndex))
    XCTAssertTrue(match.range.isEmpty)
  }

  func testInvertedEndBeforeNewlineWithScalarSemantics() {
    let regex = Regex {
      "a"
      Anchor.endOfSubjectBeforeNewline.inverted
      "\r\n"
    }.matchingSemantics(.unicodeScalar)
    // CRLF is two scalars, but a single grapheme cluster.
    XCTAssertNotNil("a\r\n".wholeMatch(of: regex))
  }

  func testInvertedAnchorBacktracksBetweenCaptures() throws {
    let regex = Regex {
      Capture { OneOrMore("a") }
      Anchor.endOfSubject.inverted
      Capture { ZeroOrMore("a") }
    }
    let match = try XCTUnwrap("aaa".wholeMatch(of: regex))
    XCTAssertEqual(match.output.1, "aa")
    XCTAssertEqual(match.output.2, "a")
  }

  func testInvertedAnchorInNegativeLookahead() {
    let regex = Regex {
      NegativeLookahead { Anchor.startOfSubject.inverted }
      "a"
    }
    XCTAssertNotNil("a".firstMatch(of: regex))
    XCTAssertNil("ba".firstMatch(of: regex))
  }

  func testInvertedFirstMatchingPosition() {
    let regex = Regex {
      Anchor.firstMatchingPositionInSubject.inverted
      "a"
    }
    let input = "aaaa"
    let matches = input.matches(of: regex)
    let offsets = matches.map {
      input.distance(from: input.startIndex, to: $0.range.lowerBound)
    }
    XCTAssertEqual(offsets, [1, 3])
  }
}
