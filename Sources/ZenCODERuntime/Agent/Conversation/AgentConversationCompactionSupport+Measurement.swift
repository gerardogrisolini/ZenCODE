//
//  AgentConversationCompactionSupport+Measurement.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 27/05/26.
//

import Foundation

extension AgentConversationCompactionSupport {
    /// Prefers a raw window that starts on the user turn opening the exchange,
    /// keeping assistant tool calls together with their results.
    static func turnAlignedRecentMessageCount(
        in messages: [AgentRuntimeMessage],
        toolSafeCount: Int
    ) -> Int {
        guard toolSafeCount > 0, toolSafeCount < messages.count else {
            return toolSafeCount
        }

        var count = toolSafeCount
        var expansion = 0
        while count < messages.count,
              expansion <= AgentConversationCompactionPolicy.turnBoundaryLookbackLimit {
            if messages[messages.count - count].role == .user {
                return count
            }
            count += 1
            expansion += 1
        }
        return toolSafeCount
    }

    static func conversationMessageCount(
        in messages: [AgentRuntimeMessage]
    ) -> Int {
        splitSystemPrompt(from: messages).conversationMessages.count
    }

    static func firstSystemPrompt(
        in messages: [AgentRuntimeMessage]
    ) -> String? {
        guard messages.first?.role == .system else { return nil }
        return messages.first?.content
    }

    static func estimatedCharacterCount(
        for message: AgentRuntimeMessage
    ) -> Int {
        var count = message.role.rawValue.count + 12
        count += message.content.count
        // Sent with the content on every request.
        count += message.turnAddition?.count ?? 0
        count += message.reasoningContent?.count ?? 0
        count += message.reasoningItemsJSON?.count ?? 0
        count += message.thinkingBlocksJSON?.count ?? 0
        count += message.toolCallID?.count ?? 0
        count += message.toolName?.count ?? 0
        count += message.toolCalls.reduce(into: 0) { toolCallCount, toolCall in
            toolCallCount += toolCall.id?.count ?? 0
            toolCallCount += toolCall.name.count
            toolCallCount += toolCall.argumentsJSON.count
        }
        count += message.attachments.reduce(into: 0) { attachmentCount, attachment in
            attachmentCount += (attachment.kind == .image ? estimatedImageTokenCount * 4 : 1_024)
                + attachment.originalFilename.count
        }
        return count
    }
}
