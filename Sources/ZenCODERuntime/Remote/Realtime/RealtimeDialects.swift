//
//  RealtimeDialects.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Creates the dialect that speaks the protocol of a live (realtime) provider.
//

import Foundation

/// The factory of the live dialects.
package enum RealtimeDialects {
    /// The dialect of `kind` for PCM16 audio at `sampleRate`. Dialects are
    /// stateless value types: the per-connection state lives in the parser
    /// each one creates.
    package static func make(_ kind: RealtimeDialectKind, sampleRate: Int = 24_000) -> any RealtimeDialect {
        switch kind {
        case .geminiLive:
            return GeminiLiveDialect(sampleRate: sampleRate)
        case let .openAIRealtime(style):
            return OpenAIRealtimeDialect(style: style)
        }
    }
}
