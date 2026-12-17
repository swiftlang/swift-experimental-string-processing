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

// NOTE: This is a model type. We want to be able to get one from
// an AST, but this isn't a natural thing to produce in the context
// of parsing or to store in an AST

struct _CharacterClassModel: Hashable {
  /// The actual character class to match.
  let cc: Representation

  /// The level (character or Unicode scalar) at which to match.
  let matchLevel: MatchingOptions.SemanticLevel

  /// If this character character class only matches ascii characters
  let isStrictASCII: Bool

  /// Whether this character class matches against an inverse,
  /// e.g \D, \S, [^abc].
  let isInverted: Bool

  init(
    cc: Representation,
    options: MatchingOptions,
    isInverted: Bool
  ) {
    self.cc = cc
    self.matchLevel = options.semanticLevel
    self.isStrictASCII = cc.isStrictAscii(options: options)
    self.isInverted = isInverted
  }

  enum Representation: UInt64, Hashable {
    /// Any character
    case any = 0
    /// Any grapheme cluster
    case anyGrapheme
    /// A decimal digit, defined as a single-scalar with general category `Nd`.
    case digit
    /// Horizontal whitespace: `[:blank:]`, i.e
    /// `[\p{gc=Space_Separator}\N{CHARACTER TABULATION}]
    case horizontalWhitespace
    /// Character.isNewline
    case newlineSequence
    /// Vertical whitespace: `[\u{0A}-\u{0D}\u{85}\u{2028}\u{2029}]`
    case verticalWhitespace
    /// Character.isWhitespace
    case whitespace
    /// A word character, defined as alphabetic, decimal, `Join_Control`, or in the
    /// general category `Mark` or `Connector_Punctuation`.
    case word
  }

  /// Returns the end of the match of this character class in the string.
  ///
  /// - Parameter str: The string to match against.
  /// - Parameter at: The index to start matching.
  /// - Parameter options: Options for the match operation.
  /// - Returns: The index of the end of the match, or `nil` if there is no match.
  func matches(
    in input: String,
    at currentPosition: String.Index,
    limitedBy end: String.Index
  ) -> String.Index? {
    // FIXME: This is only called in custom character classes that contain builtin
    // character classes as members (ie: [a\w] or set operations), is there
    // any way to avoid that? Can we remove this somehow?
    guard currentPosition < end else {
      return nil
    }

    let isScalarSemantics = matchLevel == .unicodeScalar

    return input.matchBuiltinCC(
      cc,
      at: currentPosition,
      limitedBy: end,
      isInverted: isInverted,
      isStrictASCII: isStrictASCII,
      isScalarSemantics: isScalarSemantics)
  }
}

extension _CharacterClassModel.Representation {
  /// Returns true if this CharacterClass should be matched by strict ascii under the given options
  func isStrictAscii(options: MatchingOptions) -> Bool {
    switch self {
    case .digit: return options.usesASCIIDigits
    case .horizontalWhitespace: return options.usesASCIISpaces
    case .newlineSequence: return options.usesASCIISpaces
    case .verticalWhitespace: return options.usesASCIISpaces
    case .whitespace: return options.usesASCIISpaces
    case .word: return options.usesASCIIWord
    default: return false
    }
  }
}

extension _CharacterClassModel {
  /// The ASCII bytes that a match of this class can *begin* with, or nil when
  /// the class offers no filtering value.
  ///
  /// This is deliberately an over-approximation, and differs from
  /// `asAsciiBitset` in two ways that matter:
  ///
  /// - It ignores `isStrictASCII`. A non-strict class also matches non-ASCII
  ///   scalars, which would make it wrong as a *matcher*, but a prefilter scan
  ///   stops at the first non-ASCII byte and offers that position as a
  ///   candidate, so a non-ASCII start is never skipped. That is what lets the
  ///   prefilter work for plain `\d` and not just `(?D)\d`.
  /// - It includes CR for `\R`, which `asAsciiBitset` refuses to lower at all,
  ///   because a CR-LF grapheme does match `\R` and so CR really is a possible
  ///   starting byte.
  ///
  /// An inverted class yields its ASCII complement, which is never selective
  /// enough to be worth using; callers filter on selectivity rather than this
  /// returning nil.
  var asciiStartBitSet: DSLTree.CustomCharacterClass.AsciiBitset? {
    let isMember: (UInt8) -> Bool
    switch cc {
    case .digit:
      isMember = { $0._asciiIsDigit }
    case .word:
      isMember = { $0._asciiIsWord }
    case .whitespace:
      isMember = { $0._asciiIsWhitespace }
    case .horizontalWhitespace:
      isMember = { $0._asciiIsHorizontalWhitespace }
    case .verticalWhitespace, .newlineSequence:
      // CR is included on purpose: it begins a CR-LF, which `\R` matches.
      isMember = { $0._asciiIsVerticalWhitespace }
    case .any, .anyGrapheme:
      // Matches every byte, so there is nothing to filter on.
      return nil
    }

    var bitset = DSLTree.CustomCharacterClass.AsciiBitset(isInverted: false)
    for byte in UInt8.min...0x7F where isMember(byte) != isInverted {
      bitset.add(byte, false)
    }

    // Soundness rests on the scan stopping at the first non-ASCII byte, since
    // a non-strict class can match non-ASCII scalars. The single-byte SIMD
    // path in `_nextPossibleMatchStart` does *not* stop there -- it strides
    // past -- and it is selected purely on `_singleASCIIByte != nil`. Every
    // class above contributes at least two ASCII bytes, so that path can
    // never be chosen for one of these sets; assert it so that a future
    // change to the member sets cannot quietly break the invariant.
    assert(
      bitset._singleASCIIByte == nil,
      "a single-byte class set would take the striding SIMD scan, which "
        + "would skip non-ASCII scalars that a non-strict class can match")
    return bitset
  }
}

extension _CharacterClassModel.Representation: CustomStringConvertible {
  var description: String {
    switch self {
    case .any: return "<any>"
    case .anyGrapheme: return "<any grapheme>"
    case .digit: return "<digit>"
    case .horizontalWhitespace: return "<horizontal whitespace>"
    case .newlineSequence: return "<newline sequence>"
    case .verticalWhitespace: return "vertical whitespace"
    case .whitespace: return "<whitespace>"
    case .word: return "<word>"
    }
  }
}

extension _CharacterClassModel: CustomStringConvertible {
  var description: String {
    return "\(isInverted ? "not " : "")\(cc)"
  }
}

extension DSLTree.Atom.CharacterClass {
  /// Converts this DSLTree CharacterClass into our runtime representation
  func asRuntimeModel(_ options: MatchingOptions) -> _CharacterClassModel {
    let cc: _CharacterClassModel.Representation
    var inverted = false
    switch self {
    case .digit:
      cc = .digit
    case .notDigit:
      cc = .digit
      inverted = true

    case .horizontalWhitespace:
      cc = .horizontalWhitespace
    case .notHorizontalWhitespace:
      cc = .horizontalWhitespace
      inverted = true

    case .newlineSequence:
      cc = .newlineSequence

    // FIXME: This is more like '.' than inverted '\R', as it is affected
    // by e.g (*CR). We should therefore really be emitting it through
    // emitDot(). For now we treat it as semantically invalid.
    case .notNewline:
      cc = .newlineSequence
      inverted = true

    case .whitespace:
      cc = .whitespace
    case .notWhitespace:
      cc = .whitespace
      inverted = true

    case .verticalWhitespace:
      cc = .verticalWhitespace
    case .notVerticalWhitespace:
      cc = .verticalWhitespace
      inverted = true

    case .word:
      cc = .word
    case .notWord:
      cc = .word
      inverted = true

    case .anyGrapheme:
      cc = .anyGrapheme
    case .anyUnicodeScalar:
      fatalError("Unsupported")
    }
    return _CharacterClassModel(cc: cc, options: options, isInverted: inverted)
  }
}


