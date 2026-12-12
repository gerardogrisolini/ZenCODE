//
//  VoiceSettingsPersistenceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
import Testing

/// The `voice` block of `settings.json`: how it is read and what is written
/// back.
@Suite
struct VoiceSettingsPersistenceTests {
    @Test
    func anAbsentVoiceBlockDecodesAsNilAndIsNotWritten() throws {
        let manifest = try Self.decode(#"{"version": 15, "models": []}"#)
        let written = try Self.encodedObject(manifest)

        #expect(manifest.voice == nil)
        #expect(written.keys.contains("voice") == false)
    }

    @Test
    func anEnabledVoiceBlockIsConfiguredAndRewrittenUnchanged() throws {
        let manifest = try Self.decode(#"{"version": 15, "models": [], "voice": {"enabled": true}}"#)
        let voice = try #require(try Self.encodedObject(manifest)["voice"] as? [String: Any])

        #expect(manifest.voice?.isConfigured == true)
        #expect(Array(voice.keys) == ["enabled"])
        #expect(voice["enabled"] as? Bool == true)
    }

    @Test
    func aDisabledVoiceBlockDecodesAsNilAndIsNotWritten() throws {
        let manifest = try Self.decode(#"{"version": 15, "models": [], "voice": {"enabled": false}}"#)
        let written = try Self.encodedObject(manifest)

        #expect(manifest.voice == nil)
        #expect(written.keys.contains("voice") == false)
    }

    @Test
    func theLanguageAndSpokenLengthKeysAreIgnoredAndDropped() throws {
        let manifest = try Self.decode(
            #"""
            {
              "version": 15,
              "models": [],
              "voice": {"enabled": true, "language": "it", "maximumSpokenCharacters": 400}
            }
            """#
        )
        let voice = try #require(try Self.encodedObject(manifest)["voice"] as? [String: Any])

        #expect(manifest.voice?.isConfigured == true)
        #expect(Array(voice.keys) == ["enabled"])
    }

    @Test(arguments: ["keyword", "walkieTalkie"])
    func theDictationVoiceModeKeysAreIgnoredAndDropped(sendMode: String) throws {
        let manifest = try Self.decode(
            #"""
            {
              "version": 15,
              "models": [],
              "voice": {
                "enabled": true,
                "macOSVoiceIdentifier": "com.apple.voice.x",
                "sendMode": "\#(sendMode)",
                "sendKeyword": "vai",
                "utteranceSilenceSeconds": 8
              }
            }
            """#
        )
        let voice = try #require(try Self.encodedObject(manifest)["voice"] as? [String: Any])

        #expect(manifest.voice?.isConfigured == true)
        #expect(Array(voice.keys) == ["enabled"])
    }

    @Test(arguments: [#""enabled": false, "#, ""])
    func theDictationVoiceModeKeysAloneAreNotKept(enabledFragment: String) throws {
        let manifest = try Self.decode(
            #"{"version": 15, "models": [], "responseLanguage": "it", "voice": {"#
                + enabledFragment
                + #""macOSVoiceIdentifier": "com.apple.voice.x", "sendMode": "keyword", "#
                + #""sendKeyword": "vai", "utteranceSilenceSeconds": 8}}"#
        )
        let written = try Self.encodedObject(manifest)

        #expect(manifest.voice == nil)
        #expect(written.keys.contains("voice") == false)
        #expect(manifest.responseLanguage == "it")
        #expect(written["responseLanguage"] as? String == "it")
    }

    @Test(arguments: [
        #""utteranceSilenceSeconds": "x""#,
        #""sendMode": 3"#,
        #""sendKeyword": {}"#,
        #""macOSVoiceIdentifier": []"#
    ], [true, false])
    func anObsoleteKeyOfAnyTypeDecodesWithoutErrorAndKeepsEnabled(fragment: String, enabled: Bool) throws {
        let manifest = try Self.decode(
            #"{"version": 15, "models": [], "voice": {"enabled": \#(enabled), "# + fragment + "}}"
        )

        #expect((manifest.voice?.isConfigured ?? false) == enabled)
    }

    private static func decode(_ fixture: String) throws -> AgentSettingsManifest {
        try JSONDecoder().decode(AgentSettingsManifest.self, from: Data(fixture.utf8))
    }

    private static func encodedObject(_ manifest: AgentSettingsManifest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
    }
}
