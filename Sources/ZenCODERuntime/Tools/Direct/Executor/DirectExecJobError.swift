//
//  DirectExecJobError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

public enum DirectExecJobError: LocalizedError {
    case unsupportedPlatform
    case tooManyJobs(limit: Int)
    case jobNotFound(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Background jobs are not supported on this platform."
        case let .tooManyJobs(limit):
            return "Too many running background jobs (limit \(limit)). Kill one with exec.job {\"action\":\"kill\",\"id\":\"...\"} or wait for a job to finish."
        case let .jobNotFound(identifier):
            return "No background job matched '\(identifier)'. Use exec.job {\"action\":\"list\"} to see known jobs."
        case let .launchFailed(message):
            return "Failed to start background job: \(message)"
        }
    }
}
