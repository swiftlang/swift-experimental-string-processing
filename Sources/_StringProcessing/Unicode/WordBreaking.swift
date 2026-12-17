//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2021-2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

internal import _RegexParser

@_spi(_Unicode)
import Swift

// TODO: Sink onto String
extension Processor {
  func atSimpleBoundary(
    _ usesAsciiWord: Bool,
    _ semanticLevel: MatchingOptions.SemanticLevel
  ) -> Bool {
    func matchesWord(at i: Input.Index) -> Bool {
      switch semanticLevel {
      case .graphemeCluster:
        // TODO: needs benchmark coverage
        return input.unicodeScalars[i].isWordScalar
          && (!usesAsciiWord || input[i].isASCII)
      case .unicodeScalar:
        // TODO: needs benchmark coverage
        let c = input.unicodeScalars[i]
        return c.isWordScalar && (c.isASCII || !usesAsciiWord)
      }
    }
    
    // FIXME: How should we handle bounds?
    // We probably need two concepts
    if subjectBounds.isEmpty { return false }
    if currentPosition == subjectBounds.lowerBound {
      return matchesWord(at: currentPosition)
    }
    if currentPosition < subjectBounds.upperBound,
       let result = input._quickASCIISimpleBoundary(
        at: currentPosition,
        semanticLevel: semanticLevel)
    {
      return result
    }

    let prevIndex = semanticLevel == .graphemeCluster
      ? input.index(before: currentPosition)
      : input.unicodeScalars.index(before: currentPosition)
    if currentPosition == subjectBounds.upperBound {
      return matchesWord(at: prevIndex)
    }
    
    let prev = matchesWord(at: prevIndex)
    let current = matchesWord(at: currentPosition)
    return prev != current
  }
}

extension String {
  /// Whether `i` is a word boundary of the text segmentation of `range`.
  ///
  /// `cache` and `cachedRange` memoize the boundaries found so
  /// far: `cache` holds every boundary in `cachedRange`.
  func isOnWordBoundary(
    at i: String.Index,
    in range: Range<String.Index>,
    using cache: inout Set<String.Index>?,
    cachedRange: inout Range<String.Index>?
  ) -> Bool {
    // TODO: needs benchmark coverage
    guard i != range.lowerBound, i != range.upperBound else {
      return true
    }
    assert(range.contains(i))

    if let result = _quickASCIIWordBoundary(at: i, lowerBound: range.lowerBound) {
      return result
    }

    // If our index is already in our cache, then this is obviously on a
    // boundary.
    if let cache = cache, cache.contains(i) {
      return true
    }
    
    // If its not in the cache AND the range of our cache includes `i`, it
    // means this index is never on a word boundary in our string. If our index
    // is outside of cachedRange, we may need to still do work to determine if
    // i is on a boundary.
    if let evaluatedRange = cachedRange, evaluatedRange.contains(i) {
      return false
    }
    
    if #available(SwiftStdlib 5.7, *) {
      // When the cached boundaries end shortly before `i`, extending them is
      // cheaper than looking for a restart point, which can't be found at all
      // in text without ASCII break points.
      let maxExtensionDistance = 64
      var canExtendCache = false
      if let r = cachedRange {
        canExtendCache = i >= r.lowerBound
          && utf8.distance(from: r.upperBound, to: i) <= maxExtensionDistance
      }
      
      // Otherwise, traverse backwards looking for a known starting point,
      // limited to ASCII to avoid using Unicode lookup tables at this point.
      let restart = canExtendCache
        ? nil
        : _asciiWordBreakRestartPoint(before: i, lowerBound: range.lowerBound)

      var end: String.Index
      if let evaluatedRange = cachedRange, i >= evaluatedRange.lowerBound,
         (restart == nil || restart! <= evaluatedRange.upperBound)
      {
        end = evaluatedRange.upperBound
      } else {
        end = restart ?? range.lowerBound
        cachedRange = end..<end
        if cache == nil {
          cache = []
        } else {
          cache!.removeAll(keepingCapacity: true)
        }
      }
      
      while end < range.upperBound, end <= i {
        // Workaround for underlying issue in https://github.com/swiftlang/swift-experimental-string-processing/issues/818
        let (inserted, _) = cache!.insert(end)
        guard inserted else { return true }
        
        end = _wordIndex(after: end)
      }
      
      cachedRange = cachedRange!.lowerBound..<end
      return cache!.contains(i)
    } else {
      return false
    }
  }

  // MARK: - ASCII fast paths

  /// Returns a Boolean value indicating whether `i` marks a simple word
  /// boundary if the characters on both sides are ASCII, or `nil` if deciding
  /// needs Unicode.
  ///
  /// - Precondition: `i` is neither the start nor the end of the subject.
  func _quickASCIISimpleBoundary(
    at i: Index,
    semanticLevel: MatchingOptions.SemanticLevel
  ) -> Bool? {
    let prevIdx = utf8.index(before: i)
    let prev = utf8[prevIdx]
    let next = utf8[i]
    guard prev._isASCII, next._isASCII else { return nil }

    switch semanticLevel {
    case .unicodeScalar:
      return prev._asciiIsWord != next._asciiIsWord
    case .graphemeCluster:
      // A Prepend scalar before `prev` would make it part of a larger
      // character, and CR-LF is a single character.
      guard !(prev == ._carriageReturn && next == ._lineFeed) else {
        return nil
      }
      if prevIdx != startIndex {
        guard utf8[utf8.index(before: prevIdx)]._isASCII else { return nil }
      }
      return prev._asciiIsWord != next._asciiIsWord
    }
  }

  /// Returns a Boolean value indicating whether `i` is a default word boundary
  /// when the characters on either side are ASCII, or `nil` if either character
  /// is non-ASCII.
  ///
  /// Matches the result of segmenting the string starting at `lowerBound`:
  /// the context before `i` is not visible past `lowerBound`, while the
  /// context after `i` extends to the end of the string.
  ///
  /// - Precondition: `i` is neither `lowerBound` nor the end of the subject.
  func _quickASCIIWordBoundary(
    at i: Index,
    lowerBound: Index
  ) -> Bool? {
    assert(i > lowerBound && i < endIndex)
    let prevIndex = utf8.index(before: i)
    let prev = utf8[prevIndex]
    let next = utf8[i]
    guard prev._isASCII, next._isASCII else { return nil }

    switch (prev._asciiWordBreakClass, next._asciiWordBreakClass) {
    case (.carriageReturn, _):
      // No word boundary within a CR-LF.
      return next != ._lineFeed
    case (.newline, _), (_, .newline), (_, .carriageReturn):
      // Word boundaries before/after newlines otherwise.
      return true
    case (.space, .space):
      // No word boundary between spaces.
      return false
    case (let p, let n) where p.isAlwaysWithinWord && n.isAlwaysWithinWord:
      // No boundary between letters, digits, adjacent letters & digits, or extenders (_).
      return false

    // A mid-word punctuation mark joins the surrounding letters only if the
    // character on the other side does as well.
    case (.letter, .midLetter), (.letter, .midNumLetQuote):
      return _quickASCIIWordBoundary(checkingCharacterAfter: i) { $0._asciiIsLetter }
    case (.midLetter, .letter), (.midNumLetQuote, .letter):
      return _quickASCIIWordBoundary(
        checkingCharacterBefore: prevIndex, lowerBound: lowerBound) { $0._asciiIsLetter }

    // Same rule for digits.
    case (.digit, .midNum), (.digit, .midNumLetQuote):
      return _quickASCIIWordBoundary(checkingCharacterAfter: i) { $0._asciiIsDigit }
    case (.midNum, .digit), (.midNumLetQuote, .digit):
      return _quickASCIIWordBoundary(
        checkingCharacterBefore: prevIndex, lowerBound: lowerBound) { $0._asciiIsDigit }

    default:
      return true
    }
  }

  /// Returns a Boolean value indicating whether `i` is a default word boundary,
  /// after evaluating to see if the ASCII character after `i` fails to join the
  /// run of characters before `i`, or `nil` if the character is non-ASCII.
  @inline(__always)
  private func _quickASCIIWordBoundary(
    checkingCharacterAfter i: Index,
    withJoiningPredicate predicate: (UInt8) -> Bool
  ) -> Bool? {
    let after = utf8.index(after: i)
    if after == utf8.endIndex { return true }
    let byte = utf8[after]
    guard byte._isASCII else { return nil }
    return !predicate(byte)
  }

  /// Returns a Boolean value indicating whether `i` is a default word boundary,
  /// after evaluating to see if the ASCII character before `i` fails to join the
  /// run of characters after `i`, or `nil` if the character is non-ASCII.
  @inline(__always)
  private func _quickASCIIWordBoundary(
    checkingCharacterBefore i: Index,
    lowerBound: Index,
    withJoiningPredicate predicate: (UInt8) -> Bool
  ) -> Bool? {
    if i == lowerBound { return true }
    let byte = utf8[utf8.index(before: i)]
    guard byte._isASCII else { return nil }
    return !predicate(byte)
  }

  /// Returns a position at or before `i` (and at or after `lowerBound`) that is
  /// a word boundary regardless of the text before it, found by scanning back
  /// at most a short distance, or `nil` if there is none in that distance.
  ///
  /// Text segmentation from the returned position yields the same boundaries
  /// as segmentation from `lowerBound`.
  func _asciiWordBreakRestartPoint(
    before i: Index,
    lowerBound: Index
  ) -> Index? {
    guard i > lowerBound else {
      return i == lowerBound ? i : nil
    }

    // Check the end-of-string condition.
    var j = i
    if j == endIndex {
      let prevIndex = utf8.index(before: j)
      let prev = utf8[prevIndex]
      if prev._isASCII &&
          (prev._asciiWordBreakClass == .newline || prev._asciiWordBreakClass == .carriageReturn)
      {
        return j
      }
      j = prevIndex
    }

    // Scan backwards for an ASCII word break.
    var scanned = 0
    while j > lowerBound, scanned < 128 {
      let prevIndex = utf8.index(before: j)
      let prev = utf8[prevIndex]
      if prev._isASCII {
        let current = utf8[j]
        switch prev._asciiWordBreakClass {
        case .newline:
          return j
        case .carriageReturn where current != ._lineFeed:
          return j
        case .space where current._isASCII && current != ._space,
          .other where current._isASCII:
          // Only an ASCII character after it can't attach to it as a
          // combining mark.
          return j
        default:
          break
        }
      }
      j = prevIndex
      scanned += 1
    }
    return j == lowerBound ? j : nil
  }
}
