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

import XCTest

@testable import _StringProcessing
@testable @_spi(RegexBuilder) import _StringProcessing

// TODO: Unit tests for the engine itself. Functional testing
// is handled by regex tests.

final class BitsetRegisterLimitTests: XCTestCase {
  func testMakeAsciiBitsetRefusesPastLimit() {
    let bitset = DSLTree.CustomCharacterClass.AsciiBitset(
      UInt8(ascii: "a"), false, false)
    var builder = MEProgram.Builder()

    XCTAssertEqual(
      builder.makeAsciiBitset(bitset, indexLimit: 2), AsciiBitsetRegister(0))
    XCTAssertEqual(
      builder.makeAsciiBitset(bitset, indexLimit: 2), AsciiBitsetRegister(1))
    XCTAssertEqual(builder.asciiBitsets.count, 2)

    // Out of registers: nothing is stored.
    XCTAssertNil(builder.makeAsciiBitset(bitset, indexLimit: 2))
    XCTAssertEqual(builder.asciiBitsets.count, 2)

    // The build functions succeed while there's room.
    XCTAssertTrue(builder.buildMatchAsciiBitset(bitset))
    XCTAssertTrue(builder.buildScalarMatchAsciiBitset(bitset))
    XCTAssertEqual(builder.instructions.count, 2)
  }

  func testLimitIsRepresentableInPayload() {
    // The last register allowed by the limit must survive a round trip
    // through a `matchBitset` payload without being truncated.
    let last = Instruction.Payload.splitValueUpperBound - 1
    for isScalar in [false, true] {
      let payload = Instruction.Payload(
        bitset: AsciiBitsetRegister(last), isScalar: isScalar)
      let (decodedScalar, register) = payload.bitsetPayload
      XCTAssertEqual(decodedScalar, isScalar)
      XCTAssertEqual(register, AsciiBitsetRegister(last))
    }
    let instruction = Instruction(
      .matchBitset,
      .init(bitset: AsciiBitsetRegister(last), isScalar: true))
    XCTAssertEqual(instruction.opcode, .matchBitset)
  }
}
