//
//  ToolHostContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import Testing
import ToolCore

@Suite
struct ToolHostContractTests {
    private static let full = ToolHostContract(
        requiresPreflight: true,
        effect: .verification,
        fileAccess: ToolFileAccess(
            editsFilesWhen: ["force", "overwrite"],
            locations: [
                ToolPathArgument(keys: ["paths", "path"], style: .pathspec, baseKey: "directory"),
                ToolPathArgument(keys: ["output"])
            ]
        ),
        liveFrames: ToolLiveFrameSource(
            guidance: "Look at the frames.",
            staleFrameHint: "Wait for a new frame.",
            unsupportedModelHint: "Read the text instead."
        )
    )

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func contract(_ json: String) throws -> ToolHostContract {
        try JSONDecoder().decode(ToolHostContract.self, from: Data(json.utf8))
    }

    @Test
    func absentFieldsAreDefaultsAndAreNotEncoded() throws {
        #expect(try Self.contract("{}") == ToolHostContract())
        #expect(try Self.json(ToolHostContract()) == "{}")
        #expect(
            try Self.json(ToolHostContract(fileAccess: ToolFileAccess(), liveFrames: ToolLiveFrameSource()))
                == #"{"fileAccess":{},"liveFrames":{}}"#
        )
        #expect(try Self.contract(#"{"liveFrames":{}}"#).liveFrames == ToolLiveFrameSource())
    }

    @Test
    func everyFieldSurvivesTheWire() throws {
        let json = try Self.json(Self.full)
        #expect(json == #"{"effect":"verification","fileAccess":{"editsFilesWhen":["force","overwrite"],"#
            + #""locations":[{"baseKey":"directory","keys":["paths","path"],"style":"pathspec"},{"keys":["output"]}]},"#
            + #""liveFrames":{"guidance":"Look at the frames.","staleFrameHint":"Wait for a new frame.","#
            + #""unsupportedModelHint":"Read the text instead."},"requiresPreflight":true}"#)
        #expect(try Self.contract(json) == Self.full)
    }

    @Test
    func editingAlwaysDiffersFromNeverEditing() throws {
        let always = try Self.contract(#"{"fileAccess":{"editsFilesWhen":[]}}"#)
        let never = try Self.contract(#"{"fileAccess":{}}"#)
        #expect(always.fileAccess?.editsFilesWhen == [])
        #expect(never.fileAccess?.editsFilesWhen == nil)
        #expect(try Self.json(always) == #"{"fileAccess":{"editsFilesWhen":[]}}"#)
    }

    /// What this version does not know must not read as a promise.
    @Test(arguments: [
        (#"{"effect":"future"}"#, ToolHostContract()),
        (#"{"effect":7,"other":true}"#, ToolHostContract()),
        (#"{"requiresPreflight":"yes"}"#, ToolHostContract(requiresPreflight: true)),
        (#"{"requiresPreflight":null}"#, ToolHostContract()),
        (#"{"fileAccess":{"editsFilesWhen":"force"}}"#, ToolHostContract(fileAccess: ToolFileAccess(editsFilesWhen: []))),
        (#"{"fileAccess":{"locations":[{"keys":["a"]},{"style":"path"}]}}"#, ToolHostContract(fileAccess: ToolFileAccess())),
        (
            #"{"fileAccess":{"locations":[{"keys":["a"],"style":"future"}]}}"#,
            ToolHostContract(fileAccess: ToolFileAccess(locations: [ToolPathArgument(keys: ["a"], style: .path)]))
        ),
        (#"{"liveFrames":{"guidance":1,"staleFrameHint":"S"}}"#, ToolHostContract(liveFrames: ToolLiveFrameSource(staleFrameHint: "S"))),
        (#"{"liveFrames":true}"#, ToolHostContract())
    ])
    func unknownValuesFallBackConservatively(json: String, expected: ToolHostContract) throws {
        #expect(try Self.contract(json) == expected)
    }

    @Test
    func aDescriptorWithoutContractEncodesByteForByteAsBefore() throws {
        let descriptor = ToolDescriptor(
            name: "sample.read",
            title: "Read",
            description: "D",
            inputSchema: "{}",
            outputSchema: "{}"
        )
        #expect(
            try Self.json(descriptor)
                == #"{"description":"D","inputSchema":"{}","name":"sample.read","outputSchema":"{}","title":"Read"}"#
        )
    }

    @Test
    func aDescriptorCarriesTheContract() throws {
        let descriptor = ToolDescriptor(name: "run", description: "D", inputSchema: "{}", hostContract: Self.full)
        let decoded = try JSONDecoder().decode(ToolDescriptor.self, from: JSONEncoder().encode(descriptor))
        #expect(decoded.hostContract == Self.full)
        #expect(descriptor.prefixed(with: "sample.").hostContract == Self.full)
    }

    /// The tool declared something the host cannot read, so its feature must
    /// answer for every call: that is not a tool that declares nothing.
    @Test(arguments: [
        ("\"future\"", ToolHostContract(requiresPreflight: true)), ("[1]", ToolHostContract(requiresPreflight: true)),
        ("false", ToolHostContract(requiresPreflight: true)), ("null", nil), ("{}", ToolHostContract())
    ] as [(String, ToolHostContract?)])
    func aContractThatIsNotAnObjectRequiresAPreflight(contract: String, expected: ToolHostContract?) throws {
        let json = #"{"name":"run","description":"D","inputSchema":"{}","hostContract":\#(contract)}"#
        #expect(try JSONDecoder().decode(ToolDescriptor.self, from: Data(json.utf8)).hostContract == expected)
    }
}
