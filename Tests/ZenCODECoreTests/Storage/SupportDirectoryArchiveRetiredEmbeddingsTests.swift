//
//  SupportDirectoryArchiveLocalEmbeddingsTests.swift
//  ZenCODE
//
//  The support directory backup leaves out `embeddings/`: the llama.cpp
//  checkout and build, the GGUF models (gigabytes, which the export would
//  read into memory to hash), and the API key and state of a running server.
//  All of it is rebuilt or downloaded again from setup.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SupportDirectoryArchiveLocalEmbeddingsTests {
    @Test
    func exportLeavesTheLocalEmbeddingDirectoryOut() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("zencode-archive-embeddings-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true).standardizedFileURL
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let model = LocalEmbeddingCatalog.qwen3Embedding0_6B

        func write(_ text: String, to url: URL) throws {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("{}\n", to: support.appendingPathComponent("settings.json"))
        try write("gguf\n", to: layout.modelFileURL(for: model))
        try write("partial\n", to: layout.modelStagingFileURL(for: model))
        try write("binary\n", to: layout.serverBinaryURL())
        try write("script\n", to: layout.buildScriptURL)
        try write("source\n", to: layout.sourceDirectory.appendingPathComponent("CMakeLists.txt"))
        try write("key\n", to: layout.apiKeyFileURL)
        try write("{}\n", to: layout.stateFileURL)
        try write("log\n", to: layout.logFileURL)
        // Only the top-level directory is excluded.
        try write("kept\n", to: support.appendingPathComponent("projects/embeddings/notes.md"))

        let collection = try SupportDirectoryArchive.collectExportEntries(
            sourceURL: support,
            archiveURL: root.appendingPathComponent("backup.tar.gz"),
            additionalExcludedArchiveURL: nil,
            fileManager: fileManager
        )

        #expect(LocalEmbeddingLayout.directoryName == "embeddings")
        #expect(layout.rootDirectory.lastPathComponent == LocalEmbeddingLayout.directoryName)
        #expect(collection.entries.map(\.path) == ["projects/embeddings/notes.md", "settings.json"])
        #expect(collection.skippedSymbolicLinks.isEmpty)
    }
}
