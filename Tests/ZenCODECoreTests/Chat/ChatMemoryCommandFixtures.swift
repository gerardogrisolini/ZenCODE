//
//  ChatMemoryCommandFixtures.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The bytes and the modification date of a file, as a read-only command must leave them.
struct ChatMemoryFileState: Equatable {
    let data: Data
    let modified: Date?
}

/// What the suites about the `/memory` commands share.
protocol ChatMemoryCommandFixtures {}

extension ChatMemoryCommandFixtures {
    static func runTurn(_ controller: ChatSessionController) async throws {
        let configuration = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
        _ = try await controller.runTurn(ChatTurnRequest(
            prompt: "Go",
            purpose: .normal,
            sessionConfiguration: configuration,
            includesActivePlanProgress: false
        ))
    }

    /// Every file and folder under `directories` with its bytes and modification date, by path: what a
    /// read-only command leaves as it found it.
    static func fileStates(in directories: URL...) throws -> [String: ChatMemoryFileState] {
        var states: [String: ChatMemoryFileState] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        for directory in directories {
            let root = directory.resolvingSymlinksInPath()
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
                continue
            }
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: Set(keys))
                states[url.resolvingSymlinksInPath().path] = ChatMemoryFileState(
                    data: values.isRegularFile == true ? try Data(contentsOf: url) : Data(),
                    modified: values.contentModificationDate
                )
            }
        }
        return states
    }
}
