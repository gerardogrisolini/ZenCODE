//
//  DS4EngineLibraryLocatorTests.swift
//  ZenCODE
//

import Crypto
import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A throwaway DS4 root (with `ds4.h`) and support directory under a UUID-named
/// temporary directory. Never touches the real support directory.
struct DS4EngineBuildFixture {
    let base: URL
    let rootDirectory: String
    let supportDirectory: URL

    init(header: String? = "/* fake ds4.h */\n") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-ds4-engine-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("ds4", isDirectory: true)
        let support = base.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if let header {
            try Data(header.utf8).write(to: root.appendingPathComponent("ds4.h"))
        }
        self.base = base
        self.rootDirectory = try AgentDS4PathGuard.canonicalRootDirectory(root.path)
        self.supportDirectory = support
    }

    func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    func writeHeader(_ header: String) throws {
        try Data(header.utf8).write(to: URL(fileURLWithPath: rootDirectory).appendingPathComponent("ds4.h"))
    }

    /// Creates a library file and (optionally) its `build.json` for `<backend>-<hash>`.
    @discardableResult
    func installLibrary(
        backend: AgentDS4RuntimeBackend,
        hash: String,
        recordedRoot: String? = nil,
        recordedBackend: String? = nil,
        arch: String? = nil,
        writeMetadata: Bool = true,
        modified: Date? = nil
    ) throws -> URL {
        let directory = DS4EngineLibraryLocator.engineDirectory(
            backend: backend,
            hash: hash,
            supportDirectory: supportDirectory
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let library = directory.appendingPathComponent(DS4EngineABI.libraryFileName)
        try Data("library".utf8).write(to: library)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: library.path)
        }
        if writeMetadata {
            let metadata = DS4EngineBuildMetadata(
                root: recordedRoot ?? rootDirectory,
                backend: recordedBackend ?? backend.rawValue,
                arch: arch,
                date: "2026-01-01T00:00:00Z",
                hash: hash,
                abiVersion: DS4EngineABI.expectedVersion
            )
            try JSONEncoder().encode(metadata).write(
                to: directory.appendingPathComponent(DS4EngineLibraryLocator.buildMetadataFileName)
            )
        }
        return library
    }
}
