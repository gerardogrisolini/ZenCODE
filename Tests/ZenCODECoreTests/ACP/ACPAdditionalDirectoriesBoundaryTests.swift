//
//  ACPAdditionalDirectoriesBoundaryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The boundary of the tools for an ACP session whose client added workspace
//  roots (`additionalDirectories`): `local.delete` asks no consent inside the
//  session's working directory or one of its additional roots, and asks it
//  outside all of them, comparing the resolved path by components and failing
//  closed.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

/// The consents a `DirectToolExecutor` asked for, and what its handler answers.
private final class ConsentRecorder: Sendable {
    private let requests = Mutex<[AgentToolAuthorizationRequest]>([])
    private let answer: Bool

    init(answering answer: Bool) {
        self.answer = answer
    }

    var handler: AgentToolAuthorizationHandler {
        { [self] request in
            requests.withLock { $0.append(request) }
            return answer
        }
    }

    var askedCount: Int {
        requests.withLock { $0.count }
    }
}

/// The directories of the boundary tests, all created, UUID-named, and under
/// one temporary directory: the working directory, two additional roots, a
/// directory next to the first root whose name starts with the root's name, and
/// one outside everything.
private struct BoundaryDirectories {
    let root: URL
    let workspace: URL
    let rootA: URL
    let rootB: URL
    let lookalike: URL
    let outside: URL

    var additionalRoots: [URL] { [rootA, rootB] }

    func makeFile(in directory: URL, named name: String = "victim-\(UUID().uuidString).txt") throws -> URL {
        let file = directory.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        return file
    }
}

extension ACPCompatibilityTests {
    private func withBoundaryDirectories(
        _ body: (BoundaryDirectories) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-additional-directories-boundary-\(UUID().uuidString)", isDirectory: true)
        let directories = BoundaryDirectories(
            root: root,
            workspace: root.appendingPathComponent("workspace", isDirectory: true),
            rootA: root.appendingPathComponent("root-a", isDirectory: true),
            rootB: root.appendingPathComponent("root-b", isDirectory: true),
            lookalike: root.appendingPathComponent("root-a-lookalike", isDirectory: true),
            outside: root.appendingPathComponent("outside", isDirectory: true)
        )
        for directory in [directories.workspace, directories.rootA, directories.rootB, directories.lookalike, directories.outside] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            try await body(directories)
        }
    }

    /// Runs a `local.delete` of `path` for `sessionID` in `directories`'s working
    /// directory, with `roots` bound to the task as a turn of the ACP session
    /// `session-under-test` binds them (none are bound when `roots` is empty);
    /// the consent, when it is asked, is `recorder`'s.
    private func deleteForTesting(
        _ path: String,
        sessionID: String? = "session-under-test",
        in directories: BoundaryDirectories,
        roots: [URL],
        recorder: ConsentRecorder
    ) async -> DirectAgentToolResult {
        let executor = DirectToolExecutor(
            authorizationHandler: recorder.handler,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        let bound = roots.isEmpty
            ? nil
            : SessionWorkspaceRoots(sessionID: "session-under-test", additionalDirectories: roots)
        return await SessionWorkspaceRoots.$current.withValue(bound) {
            await executor.execute(
                sessionID: sessionID,
                toolCall: DirectAgentToolCall(
                    id: "call-\(UUID().uuidString)",
                    name: "local.delete",
                    argumentsObject: ["path": path],
                    argumentsJSON: "{}"
                ),
                workingDirectory: directories.workspace,
                allowedToolNames: nil
            )
        }
    }

    @Test
    func localDeleteInsideAnAdditionalRootAsksNoConsent() async throws {
        try await withBoundaryDirectories { directories in
            // A handler that refuses everything proves no consent was asked:
            // the files are deleted all the same.
            let recorder = ConsentRecorder(answering: false)
            let inWorkspace = try directories.makeFile(in: directories.workspace)
            let inRootA = try directories.makeFile(in: directories.rootA)
            let inRootB = try directories.makeFile(in: directories.rootB)
            let nested = directories.rootB.appendingPathComponent("nested", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let inNested = try directories.makeFile(in: nested)

            for victim in [inWorkspace, inRootA, inRootB, inNested] {
                let result = await deleteForTesting(
                    victim.path,
                    in: directories,
                    roots: directories.additionalRoots,
                    recorder: recorder
                )
                #expect(result.status == .completed)
                #expect(!FileManager.default.fileExists(atPath: victim.path))
            }
            #expect(recorder.askedCount == 0)

            // A relative path is still taken from the working directory, and
            // reaches a root by its own components.
            let viaRelative = try directories.makeFile(in: directories.rootA)
            let relativeResult = await deleteForTesting(
                "../root-a/\(viaRelative.lastPathComponent)",
                in: directories,
                roots: directories.additionalRoots,
                recorder: recorder
            )
            #expect(relativeResult.status == .completed)
            #expect(!FileManager.default.fileExists(atPath: viaRelative.path))
            #expect(recorder.askedCount == 0)
        }
    }

    @Test
    func localDeleteOutsideTheWorkspaceStillAsksConsent() async throws {
        try await withBoundaryDirectories { directories in
            let recorder = ConsentRecorder(answering: false)
            let outsideFile = try directories.makeFile(in: directories.outside)
            let lookalikeFile = try directories.makeFile(in: directories.lookalike)
            let escapedFile = try directories.makeFile(in: directories.outside)

            // The directories the client did not add: outside, and the one
            // whose name only starts like a root's.
            for victim in [outsideFile, lookalikeFile] {
                let result = await deleteForTesting(
                    victim.path,
                    in: directories,
                    roots: directories.additionalRoots,
                    recorder: recorder
                )
                #expect(result.status == .permissionDenied)
                #expect(FileManager.default.fileExists(atPath: victim.path))
            }
            // `..` out of a root, from an absolute path and from a relative one.
            let escapes = [
                directories.rootA.path + "/../outside/" + escapedFile.lastPathComponent,
                "../root-b/../outside/" + escapedFile.lastPathComponent
            ]
            for escape in escapes {
                let result = await deleteForTesting(
                    escape,
                    in: directories,
                    roots: directories.additionalRoots,
                    recorder: recorder
                )
                #expect(result.status == .permissionDenied)
                #expect(FileManager.default.fileExists(atPath: escapedFile.path))
            }
            #expect(recorder.askedCount == 4)

            // A root itself is gated, as the working directory is.
            let root = await deleteForTesting(
                directories.rootA.path,
                in: directories,
                roots: directories.additionalRoots,
                recorder: recorder
            )
            #expect(root.status == .permissionDenied)
            #expect(FileManager.default.fileExists(atPath: directories.rootA.path))
            #expect(recorder.askedCount == 5)

            // With the consent given, the same call goes through.
            let approving = ConsentRecorder(answering: true)
            let approved = await deleteForTesting(
                outsideFile.path,
                in: directories,
                roots: directories.additionalRoots,
                recorder: approving
            )
            #expect(approved.status == .completed)
            #expect(approving.askedCount == 1)
            #expect(!FileManager.default.fileExists(atPath: outsideFile.path))
        }
    }

    @Test
    func theRootsOfAnotherSessionOrNoSessionGrantNothing() async throws {
        try await withBoundaryDirectories { directories in
            let recorder = ConsentRecorder(answering: false)
            let victim = try directories.makeFile(in: directories.rootA)

            // Without the roots bound, a call in a root asks, as it always did.
            let unbound = await deleteForTesting(victim.path, in: directories, roots: [], recorder: recorder)
            #expect(unbound.status == .permissionDenied)
            // The roots belong to one session: a call of another one (a
            // delegated agent works in a session of its own), or of none, does
            // not read them, and its workspace is its working directory.
            for sessionID in ["another-session", nil] {
                let result = await deleteForTesting(
                    victim.path,
                    sessionID: sessionID,
                    in: directories,
                    roots: directories.additionalRoots,
                    recorder: recorder
                )
                #expect(result.status == .permissionDenied)
            }
            #expect(recorder.askedCount == 3)
            #expect(FileManager.default.fileExists(atPath: victim.path))

            // The working directory keeps being the workspace of every call.
            let inWorkspace = try directories.makeFile(in: directories.workspace)
            let result = await deleteForTesting(
                inWorkspace.path,
                sessionID: "another-session",
                in: directories,
                roots: directories.additionalRoots,
                recorder: recorder
            )
            #expect(result.status == .completed)
            #expect(recorder.askedCount == 3)
        }
    }

    @Test
    func theBoundaryComparesResolvedPathsByComponentsAndFailsClosed() async throws {
        try await withBoundaryDirectories { directories in
            let workspace = directories.workspace
            let roots = directories.additionalRoots
            func inside(_ path: String, roots: [URL] = roots) -> Bool {
                do {
                    return try DirectToolExecutor.fileMutationAuthorizationRequest(
                        sessionID: "session",
                        toolCall: DirectAgentToolCall(
                            id: "call",
                            name: "local.delete",
                            argumentsObject: ["path": path],
                            argumentsJSON: ""
                        ),
                        workingDirectory: workspace,
                        additionalWorkspaceRoots: roots
                    ) == nil
                } catch {
                    // The path leads to the support directory: refused, not asked.
                    return false
                }
            }

            // Inside a root, by path components.
            #expect(inside(directories.rootA.appendingPathComponent("file").path))
            #expect(inside(directories.rootB.appendingPathComponent("a/b/c").path))
            #expect(inside(workspace.appendingPathComponent("file").path))
            #expect(inside("file"))
            // The same paths without the roots, as before the feature.
            #expect(!inside(directories.rootA.appendingPathComponent("file").path, roots: []))
            #expect(inside(workspace.appendingPathComponent("file").path, roots: []))

            // A root is not its own child, and neither is the working directory.
            #expect(!inside(directories.rootA.path))
            #expect(!inside(workspace.path))
            #expect(!inside(directories.root.path))
            // A name that starts like a root's is another directory.
            #expect(!inside(directories.lookalike.appendingPathComponent("file").path))
            #expect(!inside(directories.rootA.path + "-lookalike"))
            // `..` and the home shortcut leave the roots.
            #expect(!inside(directories.rootA.path + "/../outside/file"))
            #expect(!inside(directories.rootA.path + "/.."))
            #expect(!inside("../outside/file"))
            #expect(!inside("~/never-in-a-root"))
            #expect(!inside("/"))

            // A symlink inside a root can be removed; a parent that is a
            // symlink to somewhere else cannot be crossed.
            let link = directories.rootA.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directories.outside)
            #expect(inside(link.path))
            #expect(!inside(link.path + "/file"))
            #expect(!inside("../root-a/link/file"))
            // What counts is where the change lands: through a symlink that leads
            // into a root it is in the root, and the link itself is outside.
            let inbound = directories.outside.appendingPathComponent("inbound", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: inbound, withDestinationURL: directories.rootB)
            #expect(inside(inbound.path + "/file"))
            #expect(!inside(inbound.path + "/../file"))
            #expect(!inside(inbound.path))
            // A root that is itself a symlink is compared resolved.
            let linkedRoot = directories.root.appendingPathComponent("linked-root", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: directories.rootB)
            #expect(inside(linkedRoot.appendingPathComponent("file").path, roots: [linkedRoot]))
            #expect(!inside(linkedRoot.appendingPathComponent("../outside/file").path, roots: [linkedRoot]))

            // ACP does not ask a root to exist: it names the directories a path
            // may be inside of, and a path inside another one is still outside.
            let missing = directories.root.appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
            #expect(inside(missing.appendingPathComponent("file").path, roots: [missing]))
            #expect(!inside(directories.outside.appendingPathComponent("file").path, roots: [missing]))

            // The root of the file system is a root a client may ask for.
            #expect(inside(directories.outside.appendingPathComponent("file").path, roots: [URL(fileURLWithPath: "/")]))
        }
    }
}
