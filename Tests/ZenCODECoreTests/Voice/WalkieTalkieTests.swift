import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

struct WalkieTalkieTests {
    @Test func oldSettingsNeverEnableAnAlwaysOpenMicrophone() throws {
        let old = try JSONDecoder().decode(AgentVoiceSettingsManifest.self, from: Data(#"{"sendMode":"keyword","sendKeyword":"vai"}"#.utf8))
        #expect(VoiceModeOptions(voice: old).sendMode == .walkieTalkie)
        #expect(VoiceModeOptions(voice: .init(sendMode: .walkieTalkie)).sendMode == .walkieTalkie)
        #expect(VoiceModeOptions(voice: .init(sendMode: .pause, sendKeyword: "vai")).sendMode == .pause)
        #expect(VoiceModeOptions(voice: nil).sendMode == .pause)
    }

    @Test func terminalRequiresPositiveReleaseCapability() {
        let pipe = Pipe()
        let reader = TerminalInteractiveLineReader(rawInput: TerminalRawInput(fileDescriptor: pipe.fileHandleForReading.fileDescriptor))
        func decode(_ sequence: String) -> TerminalInteractiveLineReader.Key {
            reader.keyFromCSI(Array(sequence.utf8))
        }
        #expect(decode("15~") == .talkKey(true))
        #expect(!reader.rawInput.reportsTalkKeyRelease)
        reader.rawInput.setWalkieTalkieKeyboard(true)
        #expect(decode("?1u") == .unknown)
        #expect(!reader.rawInput.reportsTalkKeyRelease)
        #expect(decode("?3u") == .unknown)
        #expect(reader.rawInput.reportsTalkKeyRelease)
        #expect(decode("15;1:1~") == .talkKey(true))
        #expect(decode("15;1:2~") == .unknown)
        #expect(decode("15;1:3~") == .talkKey(false))
        #expect(decode("57368u") == .talkKey(true))
        #expect(decode("57368;1:1u") == .talkKey(true))
        #expect(decode("57368;1:3u") == .talkKey(false))
        #expect(decode("57369;1:1u") == .unknown)
        #expect(decode("3;1:3~") == .unknown)
        #expect(decode("1;1:3D") == .unknown)
        #expect(decode("O") == .lostFocus)
        reader.rawInput.setWalkieTalkieKeyboard(false)
        #expect(!reader.rawInput.reportsTalkKeyRelease)
    }

    @Test func keyboardHoldNeverStartsFromRepeatOrWithoutAReleaseSource() async {
        let pipe = Pipe()
        let raw = TerminalRawInput(fileDescriptor: pipe.fileHandleForReading.fileDescriptor)
        let localKey = Mutex(false)
        let reader = TerminalInteractiveLineReader(rawInput: raw, modifierKeyState: .init(isF5Pressed: { localKey.withLock { $0 } }))
        reader.withPanelLock { state in
            state.panelVoiceState.isOn = true
            state.panelVoiceState.usesWalkieTalkie = true
        }
        let edges = Mutex<[String]>([])
        let step = Mutex(0)
        await reader.runPanelInputLoop(statusBar: TerminalStatusBar(isEnabled: false), onEvent: { event in
            switch event {
            case let .talkKey(down): edges.withLock { $0.append(down ? "down" : "up") }
            case .talkKeyUnavailable: edges.withLock { $0.append("unavailable") }
            case .cancelTalkKey: edges.withLock { $0.append("cancel") }
            default: break
            }
        }, readNextTimedResult: { _ in
            let i = step.withLock { i in defer { i += 1 }; return i }
            let result: TerminalInteractiveLineReader.KeyReadResult
            switch i {
            case 0: result = .key(.talkKey(true)) // plain F5 alone is not proof
            case 1, 2: localKey.withLock { $0 = true }; result = .key(.talkKey(true))
            case 3: localKey.withLock { $0 = false }; result = .timedOut // no new byte required
            case 4: localKey.withLock { $0 = true }; result = .key(.talkKey(true))
            case 5: result = .key(.lostFocus)
            default: return nil
            }
            return .init(result: result, timestampMilliseconds: UInt64(i))
        })
        #expect(edges.withLock { $0 } == ["unavailable", "down", "up", "down", "cancel"])
    }

    @Test func heldWaveAdvertisesTheActualLength() {
        let header = SherpaHeldRecording.pcmHeader(bytes: 32_000)
        #expect(header.count == 44)
        #expect(Array(header[4..<8]) == [0x24, 0x7d, 0, 0])
        #expect(Array(header.suffix(4)) == [0, 0x7d, 0, 0])
    }
}
