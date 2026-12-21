//
//  SupportDirectoryArchiveRetiredEmbeddingsTests.swift
//  ZenCODE
//
//  The support directory backup leaves out `embeddings/`, the folder left by
//  ZenCODE 10.1.0-10.2.0 for the local embedding server: the server checkout
//  and build, the GGUF models (gigabytes, which the export would read into
//  memory to hash), and the API key of the server. No release reads it any
//  more, but it may still be on disk.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SupportDirectoryArchiveRetiredEmbeddingsTests {
    @Test
    func exportLeavesTheRetiredEmbeddingsDirectoryOut() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("zencode-archive-embeddings-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true).standardizedFileURL

        func write(_ text: String, to url: URL) throws {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("{}\n", to: support.appendingPathComponent("settings.json"))
        try write("gguf\n", to: support.appendingPathComponent("embeddings/models/x.gguf"))
        try write("key\n", to: support.appendingPathComponent("embeddings/runtime/api-key"))
        try write("source\n", to: support.appendingPathComponent("embeddings/llama.cpp/source/CMakeLists.txt"))
        // Only the top-level directory is excluded.
        try write("kept\n", to: support.appendingPathComponent("projects/embeddings/notes.md"))

        let collection = try SupportDirectoryArchive.collectExportEntries(
            sourceURL: support,
            archiveURL: root.appendingPathComponent("backup.tar.gz"),
            additionalExcludedArchiveURL: nil,
            fileManager: fileManager
        )

        #expect(SupportDirectoryArchive.retiredEmbeddingsDirectoryName == "embeddings")
        #expect(collection.entries.map(\.path) == ["projects/embeddings/notes.md", "settings.json"])
        #expect(collection.skippedSymbolicLinks.isEmpty)
    }
}
