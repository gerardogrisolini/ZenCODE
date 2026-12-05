//
//  RealtimeDialects.swift
//  ZenCODE
//
//  Creates the dialect that speaks the protocol of a live (realtime) provider.
//

import Foundation

/// The factory of the live dialects.
package enum RealtimeDialects {
    /// The dialect of `kind`. Dialects are stateless value types: the
    /// per-connection state lives in the parser each one creates.
    package static func make(_ kind: RealtimeDialectKind) -> any RealtimeDialect {
        switch kind {
        case .geminiLive:
            return GeminiLiveDialect()
        case let .openAIRealtime(style):
            return OpenAIRealtimeDialect(style: style)
        }
    }
}
