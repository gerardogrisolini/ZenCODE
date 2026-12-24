//
//  LocalFileMutation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import Foundation

/// What a call of a mutating file tool is about to change, from the arguments as
/// the tool itself reads them.
public struct LocalFileMutation: Sendable {
    public struct Target: Sendable {
        /// The path as the tool resolves it, symlinks not followed.
        public let url: URL
        public let access: LocalPathAccess

        /// Where the change lands: the path with its symlinks resolved, the last
        /// one only when the tool goes through it.
        public var resolvedPath: String {
            LocalPathResolution.resolved(url.path, followingLastLink: access == .contents)
        }
    }

    public enum Operation: Sendable {
        case write, append, edit, applyPatch, makeDirectory
        case delete(recursive: Bool)
        /// The source, then the destination.
        case move(overwriting: Bool)
    }

    public let operation: Operation
    public let targets: [Target]
}

/// A file tool that changes files: its paths come from ``mutation(of:context:)``
/// in `run` too, so the host decides on the ones the tool then uses.
protocol LocalMutatingTool: FeatureTool {
    /// Throws what the tool throws for arguments it cannot use.
    static func mutation(of input: Input, context: FeatureContext) throws -> LocalFileMutation
}

extension LocalMutatingTool {
    /// The only path of a tool that has one.
    static func target(of input: Input, context: FeatureContext) throws -> URL {
        try mutation(of: input, context: context).targets[0].url
    }

    static func mutation(inputData: Data, context: FeatureContext) throws -> LocalFileMutation {
        try mutation(of: JSONDecoder().decode(Input.self, from: inputData), context: context)
    }
}

extension LocalFileMutation {
    /// The mutation of the first given path, for the tools with one.
    static func one(
        _ operation: Operation,
        _ paths: String?...,
        access: LocalPathAccess = .contents,
        context: FeatureContext
    ) throws -> LocalFileMutation {
        let url = try LocalToolsSupport.requiredPath(paths, for: access, context: context)
        return LocalFileMutation(operation: operation, targets: [Target(url: url, access: access)])
    }
}

extension LocalFeatureTools {
    /// What the call would change, `nil` when `toolName` is not a mutating file
    /// tool. Throws what the tool would throw for arguments it cannot use, and
    /// ``LocalProtectedFileError`` for a file protected by
    /// ``LocalProtectedFiles/current``.
    public static func mutation(
        byToolNamed toolName: String,
        inputData: Data,
        context: FeatureContext
    ) throws -> LocalFileMutation? {
        try mutatingTools.first { type(of: $0).name == toolName }.map {
            try type(of: $0).mutation(inputData: inputData, context: context)
        }
    }

    /// Whether ``mutation(byToolNamed:inputData:context:)`` knows `toolName`.
    public static func isMutating(toolNamed toolName: String) -> Bool {
        mutatingTools.contains { type(of: $0).name == toolName }
    }

    static let mutatingTools: [any LocalMutatingTool] = [
        LocalWriteFileTool(),
        LocalReplaceTool(),
        LocalEditFileTool(),
        LocalMultiEditTool(),
        LocalAppendTool(),
        LocalMakeDirectoryTool(),
        LocalDeleteTool(),
        LocalMoveTool(),
        LocalApplyPatchTool()
    ]
}
