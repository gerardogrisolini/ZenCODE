//
//  DirectProcessToolDescriptors.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

enum DirectProcessTools {
#if canImport(Darwin) || canImport(Glibc)
    /// What the model has to know of the sandbox of `local.exec`
    /// (``DirectExecSandboxes``).
    private static let sandboxDescription: String = {
        #if os(macOS)
        let failing = "does not work in a sandbox (those that start their own, such as swift build, test, run, and package, and xcodebuild)"
        #else
        let failing = "does not work in a sandbox"
        #endif
        return "Commands that the user has not approved run in a sandbox: they have no network, and write only in the session's workspace, the temporary directories, and the caches of the build tools. Set unsandboxed=true for a command that needs the network, has to write elsewhere, or \(failing): the user is asked, unless the command is already approved."
    }()

    static let descriptors: [DirectToolDescriptor] = [
        DirectToolDescriptor(
            name: "local.exec",
            description: "Runs a shell command and returns stdout, stderr, and exit code. Every call is a new shell that already starts in the session's working directory, and a cd does not carry over to the next call: never start a command with cd to the working directory. Set background=true to start a long-running command (dev server, watcher, tail) as a background job and return its job id immediately; manage it with exec.job. Reserve this for commands not covered by dedicated file, text, search, Git, web, memory, or feature tools. \(sandboxDescription)",
            inputSchema: #"{"type":"object","properties":{"command":{"type":"string"},"workingDirectory":{"type":"string","description":"Only to run in another directory, absolute or relative to the session's working directory. Omit it otherwise."},"background":{"type":"boolean","description":"Start the command as a background job and return a job id immediately."},"timeoutSeconds":{"type":"number"},"unsandboxed":{"type":"boolean","description":"Run the command outside the sandbox, if the user approves it."}},"required":["command"]}"#,
            presentation: .standard(
                title: "Command",
                action: "Run",
                kind: .execute,
                targetKeyPaths: ["command"],
                targetFormat: .command
            )
        ),
        DirectToolDescriptor(
            name: "exec.job",
            description: "Manages background jobs started by local.exec with background=true. action=poll returns job status plus new output since offset; action=kill terminates a job; action=list lists known jobs.",
            inputSchema: #"{"type":"object","properties":{"action":{"type":"string","enum":["poll","kill","list"]},"id":{"type":"string"},"offset":{"type":"number","description":"Byte offset returned by the previous poll; only newer output is returned."}},"required":["action"]}"#,
            presentation: .standard(
                title: "Background job",
                action: "Manage",
                kind: .manage,
                targetKeyPaths: ["id", "jobID", "job_id", "action"]
            )
        )
    ]
#endif
}
