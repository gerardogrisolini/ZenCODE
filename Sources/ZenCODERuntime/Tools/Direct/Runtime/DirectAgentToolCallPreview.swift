//
//  DirectAgentToolCallPreview.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/11/26.
//

/// What a channel is told about a tool call the model is still writing, for
/// live presentation only.
///
/// It arrives in stream order while the call is generated, before its
/// ``DirectAgentEvent/toolCallStarted(_:)``. It is never recorded in the
/// transcript, the session history, or any wire or persisted format, and a
/// consumer with nothing to show for it ignores it.
public enum DirectAgentToolCallPreview: Sendable, Equatable {
    /// The model started writing a tool call, so the text before it is
    /// complete. The remote providers that stream their tool calls emit it.
    case callBegan
}
