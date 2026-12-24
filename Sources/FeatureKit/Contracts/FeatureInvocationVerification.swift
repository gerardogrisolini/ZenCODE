import Foundation

/// Transient evidence that an invocation verified the workspace, for a tool that
/// builds or tests it. It is advisory: it crosses only the local feature-process
/// boundary, a host that cannot read it ignores it, and it is never persisted.
public struct FeatureInvocationVerification: Codable, Hashable, Sendable {
    /// Identifies what was verified: two runs of the same verification have the
    /// same value, so a pass can be matched with an earlier failure.
    public let invocation: String
    public let succeeded: Bool
    /// The outcome in the feature's own words, without raw logs.
    public let summary: String

    public init(invocation: String, succeeded: Bool, summary: String) {
        self.invocation = invocation
        self.succeeded = succeeded
        self.summary = summary
    }
}

/// Adopt this protocol on a feature tool's output when the invocation is a
/// verification. Return `nil` when its outcome is not conclusive, for example
/// after a timeout.
public protocol FeatureInvocationVerificationProviding: Sendable {
    var featureInvocationVerification: FeatureInvocationVerification? { get }
}
