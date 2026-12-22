//
//  MemoryVerificationTestCheckout.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 20/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A throwaway checkout, `workspace`, next to a directory outside it,
/// `outside`, both under one UUID-named temporary directory.
struct Checkout {
    let base: URL
    let root: URL
    let outside: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-verification-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("workspace", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    /// A synthetic file at `path` under `directory` (the checkout by default),
    /// modified at `date`.
    @discardableResult
    func file(_ path: String, in directory: URL? = nil, modifiedAt date: Date) throws -> URL {
        let url = (directory ?? root).appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("synthetic\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return url
    }

    func directory(_ path: String) throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(path, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    /// A symbolic link at `path` in the checkout whose destination is the text
    /// `destination`.
    func link(_ path: String, to destination: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }
}
