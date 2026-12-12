//
//  ToolDescriptorContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import ToolCore

@Suite
struct ToolDescriptorContractTests {
    @Test
    func encodingExcludesRuntimeIdentityAndPreservesDescriptorFields() throws {
        let descriptor = ToolDescriptor(
            name: "local.read",
            title: "Read file",
            description: "Reads a UTF-8 file.",
            inputSchema: #"{"type":"object"}"#,
            outputSchema: #"{"type":"string"}"#
        )

        let encoded = try JSONEncoder().encode(descriptor)
        let value = try JSONDecoder().decode(JSONValue.self, from: encoded)
        let fields = try #require(value.objectValue)

        #expect(fields["id"] == nil)
        #expect(fields["name"] == .string("local.read"))
        #expect(fields["title"] == .string("Read file"))
        #expect(fields["description"] == .string("Reads a UTF-8 file."))
        #expect(fields["inputSchema"] == .string(#"{"type":"object"}"#))
        #expect(fields["outputSchema"] == .string(#"{"type":"string"}"#))
    }


}
