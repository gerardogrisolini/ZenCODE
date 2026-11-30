//
//  VoiceModeSetupTests.swift
//  ZenCODECoreTests
//
//  The Send mode of `zen --setup` > Voice mode: the menu that offers it, the
//  word it stores, and the mode a saved value stands for, 6.3.0's
//  `walkieTalkie` included.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Voice mode setup")
struct VoiceModeSetupTests {
    @Test("The macOS voice menu starts with the send mode")
    func theVoiceMenuStartsWithTheSendMode() {
        let items = ZenCODESetupRunner.speechVoiceMenuItems(
            installedVoices: [],
            localeIdentifier: "it-IT"
        )
        #expect(items.first?.value == .sendMode)
        #expect(items.first?.title == "Send mode")
        #expect(items.first?.detail == "after 5 s of silence")
    }

    @Test("Choosing the word stages it with the word mode")
    func choosingTheWordStagesItWithTheWordMode() throws {
        let manifest = ZenCODESetupRunner.configureSendMode(
            manifest: nil,
            write: { _ in },
            selectOne: { _, items, selected in
                #expect(items.map(\.title) == ["After a pause", "On a word", "Back"])
                #expect(selected == .pause)
                return .keyword
            },
            promptKeyword: { saved in
                #expect(saved == nil)
                return "vai"
            }
        )
        #expect(manifest?.voice?.sendMode == .keyword)
        #expect(manifest?.voice?.sendKeyword == "vai")
        #expect(manifest?.voice?.isEmpty == false)
        // The setup summary names the word.
        #expect(ZenCODESetupRunner.voiceOptionsSetupSuffix(manifest: manifest) == " · send on \u{201C}vai\u{201D}")
    }

    @Test("A walkie-talkie mode saved by 6.3.0 keeps the word mode that wrote it")
    func aWalkieTalkieModeSavedBy630KeepsTheWordModeItMeant() throws {
        let legacy = try Self.voice(
            #"{"version":15,"models":[],"voice":{"enabled":true,"sendMode":"walkieTalkie","sendKeyword":"vai"}}"#
        )
        // 6.3.0 wrote that value in place of `keyword`, keeping the word.
        #expect(legacy.sendMode == .keyword)
        #expect(VoiceModeOptions(voice: legacy).sendKeyword?.text == "vai")
        // The next save stores the mode it means.
        let saved = try #require(String(data: JSONEncoder().encode(legacy), encoding: .utf8))
        #expect(saved.contains("\"sendMode\":\"keyword\""))

        // Chosen without a word in 6.3.0, it has nothing worth storing.
        let withoutWord = try JSONDecoder().decode(
            AgentSettingsManifest.self,
            from: Data(#"{"version":15,"models":[],"voice":{"sendMode":"walkieTalkie"}}"#.utf8)
        )
        #expect(withoutWord.voice == nil)
        #expect(VoiceModeOptions(voice: withoutWord.voice).sendKeyword == nil)

        // A mode this version does not know is "After a pause" as well.
        let unknown = try Self.voice(
            #"{"version":15,"models":[],"voice":{"sendMode":"walkieTalkie2","sendKeyword":"vai"}}"#
        )
        #expect(unknown.sendMode == nil)
        #expect(VoiceModeOptions(voice: unknown).sendKeyword == nil)

        // A word without a usable value never selects the word mode.
        let blank = try Self.voice(#"{"version":15,"models":[],"voice":{"sendMode":"walkieTalkie","sendKeyword":"..."}}"#)
        #expect(blank.sendMode == nil)
    }

    private static func voice(_ json: String) throws -> AgentVoiceSettingsManifest {
        let data = try #require(json.data(using: .utf8))
        let manifest = try JSONDecoder().decode(AgentSettingsManifest.self, from: data)
        return try #require(manifest.voice)
    }
}
