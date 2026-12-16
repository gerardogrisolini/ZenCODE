//
//  TextSafetyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Testing
@testable import ZenCODERuntime

/// The characters every front end neutralizes in an untrusted row.
@Suite
struct TextSafetyTests {
    @Test
    func controlBidiAndJoinScalarsAreUnsafe() {
        for value: UInt32 in [0x00, 0x09, 0x0A, 0x1B, 0x7F, 0x85, 0x200D, 0x200E, 0x202E, 0x2066] {
            let scalar = Unicode.Scalar(value)!
            #expect(TextSafety.isUnsafe(scalar), "U+\(String(value, radix: 16, uppercase: true))")
        }
    }

    @Test
    func ordinaryScalarsAreSafe() {
        for scalar in "aZ0 ~é字🙂\u{0301}".unicodeScalars {
            #expect(TextSafety.isUnsafe(scalar) == false, "U+\(String(scalar.value, radix: 16, uppercase: true))")
        }
    }

    @Test
    func aCharacterIsUnsafeWhenAnyOfItsScalarsIs() {
        #expect(TextSafety.hasUnsafeScalar("a") == false)
        #expect(TextSafety.hasUnsafeScalar("e\u{0301}") == false)
        #expect(TextSafety.hasUnsafeScalar("\u{1B}"))
        // A join control extends the character before it, which then counts.
        #expect(TextSafety.hasUnsafeScalar("a\u{200D}"))
    }
}
