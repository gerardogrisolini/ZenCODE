//
//  DS4EngineStartingStatusTests.swift
//  ZenCODE
//
//  The options the DS4 engine opens with, shown in the chat when it starts:
//  their rendering, the status the registry reports, and the notice that
//  presents them.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("DS4 engine starting options")
struct DS4EngineStartingOptionsTests {
    @Test
    func theCommandLineIsTheEffectiveOptionsInOrder() {
        let configuration = DS4EngineConfiguration(
            libraryURL: URL(fileURLWithPath: "/tmp/zencode-ds4-tests/libzencode-ds4.dylib"),
            options: [
                DS4EngineOption(key: "ds4_root", value: "/root"),
                DS4EngineOption(key: "model_path", value: "/root/m.gguf"),
                DS4EngineOption(key: "backend", value: "metal"),
                DS4EngineOption(key: "glm_mtp", value: "1")
            ],
            contextSize: 65536,
            sessionCapacity: 2,
            buildHint: ""
        )

        #expect(
            configuration.commandLine
                == "ds4_root=/root model_path=/root/m.gguf backend=metal glm_mtp=1 context_size=65536"
        )
        #expect(configuration.commandLine == configuration.effectiveOptions.map(\.keyValue).joined(separator: " "))
    }

    @Test
    func anOptionThatSetsTheContextIsNotAddedAgain() {
        let configuration = DS4EngineConfiguration.mock(
            contextSize: 4096,
            sessionCapacity: 2,
            extraOptions: [
                DS4EngineOption(key: "context_size", value: "8192"),
                DS4EngineOption(key: "extra_arg", value: "--first"),
                DS4EngineOption(key: "extra_arg", value: "two words")
            ]
        )

        #expect(
            configuration.commandLine
                == "model_path=/tmp/zencode-ds4-tests/model.gguf context_size=8192 "
                + "extra_arg=--first extra_arg=two words"
        )
        #expect(configuration.effectiveOptions.filter { $0.key == "context_size" }.count == 1)
    }

    @Test(arguments: [1, 2, 3, 8])
    func theSessionCapacityIsNeverPassedToTheEngine(sessionCapacity: Int) {
        let configuration = DS4EngineConfiguration.mock(sessionCapacity: sessionCapacity)

        #expect(configuration.sessionCapacity == sessionCapacity)
        #expect(!configuration.effectiveOptions.contains { $0.key == "session_count" })
        #expect(!configuration.commandLine.contains("session_count"))
    }

    @Test
    func theSessionCapacityDefaultsToTheConstantAndIsAtLeastOne() {
        let configuration = DS4EngineConfiguration(
            libraryURL: URL(fileURLWithPath: "/tmp/zencode-ds4-tests/libzencode-ds4.dylib"),
            options: [DS4EngineOption(key: "model_path", value: "/root/m.gguf")],
            contextSize: 4096,
            buildHint: ""
        )

        #expect(DS4EngineConfiguration.defaultSessionCapacity == 2)
        #expect(configuration.sessionCapacity == DS4EngineConfiguration.defaultSessionCapacity)
        #expect(DS4EngineConfiguration.mock().sessionCapacity == DS4EngineConfiguration.defaultSessionCapacity)
        #expect(DS4EngineConfiguration.mock(sessionCapacity: 0).sessionCapacity == 1)
        #expect(DS4EngineConfiguration.mock(sessionCapacity: -3).sessionCapacity == 1)
    }

    @Test
    func theProductionConfigurationUsesTheDefaultSessionCapacityAndPassesNoneToTheEngine() throws {
        let fixture = try DS4EngineBuildFixture()
        defer { fixture.remove() }
        let model = URL(fileURLWithPath: fixture.rootDirectory).appendingPathComponent("flash.gguf")
        try Data(repeating: 0x47, count: 64).write(to: model)
        let manifest = try AgentDS4RuntimeManifest(rootDirectory: fixture.rootDirectory, modelRelativePath: "flash.gguf")
        let hash = try DS4EngineLibraryLocator.sourceHash(rootDirectory: fixture.rootDirectory)
        try fixture.installLibrary(backend: .metal, hash: hash)

        let configuration = try DS4EngineConfigurationMapping.configuration(
            for: manifest,
            supportDirectory: fixture.supportDirectory
        )

        #expect(configuration.sessionCapacity == DS4EngineConfiguration.defaultSessionCapacity)
        #expect(!configuration.effectiveOptions.contains { $0.key.hasPrefix("session_") })
        #expect(!configuration.commandLine.contains("session_"))
    }
}

@Suite("DS4 engine starting status")
struct DS4EngineStartingStatusTests {
    private struct OpenFailure: Error {}

    private static func recorder() -> (box: DS4TestBox<[DS4EngineStatus]>, handler: DS4EngineRegistry.StatusHandler) {
        let box = DS4TestBox<[DS4EngineStatus]>([])
        return (box, { status in box.update { $0.append(status) } })
    }

    @Test
    func anOpenReportsTheOptionsOnceAndASecondRequestReportsNothing() async throws {
        let configuration = DS4EngineConfiguration.mock(extraOptions: [
            DS4EngineOption(key: "glm_mtp", value: "1")
        ])
        let registry = DS4EngineRegistry(factory: MockDS4Engine.factory { MockDS4Engine(configuration: $0) })
        let (statuses, handler) = Self.recorder()

        _ = try await registry.engine(for: configuration, onStatus: handler)
        #expect(statuses.value == [.starting(command: configuration.commandLine)])
        #expect(configuration.commandLine.contains("glm_mtp=1"))

        let (second, secondHandler) = Self.recorder()
        _ = try await registry.engine(for: configuration, onStatus: secondHandler)
        #expect(second.value.isEmpty)
        #expect(statuses.value.count == 1)
    }

    @Test
    func theStartingStatusComesBeforeTheMessagesOfTheFactory() async throws {
        let configuration = DS4EngineConfiguration.mock()
        let registry = DS4EngineRegistry { configuration, onStatus in
            await onStatus(.message("Opening DS4 engine for model.gguf"))
            return MockDS4Engine(configuration: configuration)
        }
        let (statuses, handler) = Self.recorder()

        _ = try await registry.engine(for: configuration, onStatus: handler)

        #expect(statuses.value == [
            .starting(command: configuration.commandLine),
            .message("Opening DS4 engine for model.gguf")
        ])
    }

    @Test
    func aFailedOpenStillReportedTheOptions() async {
        let configuration = DS4EngineConfiguration.mock()
        let registry = DS4EngineRegistry { _, _ in throw OpenFailure() }
        let (statuses, handler) = Self.recorder()

        await #expect(throws: OpenFailure.self) {
            _ = try await registry.engine(for: configuration, onStatus: handler)
        }

        #expect(statuses.value == [.starting(command: configuration.commandLine)])
    }

    @Test
    func theChatEventOfEachStatus() {
        guard case let .engineStarting(command) = DS4EngineStatus.starting(command: "glm_mtp=1").directAgentEvent else {
            Issue.record("`.starting` must map to `.engineStarting`")
            return
        }
        #expect(command == "glm_mtp=1")

        guard case let .status(message) = DS4EngineStatus.message("Opening").directAgentEvent else {
            Issue.record("`.message` must map to `.status`")
            return
        }
        #expect(message == "Opening")
    }
}

@Suite("ChatSessionNotice engine starting")
struct ChatSessionNoticeEngineStartingTests {
    @Test
    func theNoticeNamesTheOptionsOnTheSystemChannel() {
        let notice = ChatSessionNotice.engineStarting(command: "x")

        #expect(ChatSessionNoticeText.text(for: notice) == "Starting DS4: x\n")
        #expect(notice.channel == .system)
    }
}
