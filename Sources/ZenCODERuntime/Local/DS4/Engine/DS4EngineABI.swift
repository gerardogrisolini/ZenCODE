//
//  DS4EngineABI.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Shared constants of the ZenCODE-owned DS4 engine shim ABI declared in
//  `Sources/ZenCODERuntime/Resources/DS4Engine/zencode_ds4_abi.h`. The dynamic
//  library is built on the user's machine and loaded at runtime, so these
//  values are the only compile-time contract between `zen` and the shim.
//

import Foundation

enum DS4EngineABI {
    /// Must equal `ZENCODE_DS4_ABI_VERSION` in `zencode_ds4_abi.h`. A library
    /// reporting a different value is treated as stale and must be rebuilt.
    /// Version 2 added `zencode_ds4_tokens_push` (exact token replay); version
    /// 3 removed the power and directional-steering functions and options;
    /// version 4 removed the session-count engine option; version 5 added
    /// `zencode_ds4_tokenize_text` and the Mistral 5 tool syntax
    /// (`ZENCODE_DS4_TOOL_SYNTAX_MISTRAL5`).
    static let expectedVersion: Int32 = 5

    /// Base name of the dynamic library produced by `Scripts/build-ds4-engine.sh`.
    static let libraryBaseName = "libzencode-ds4"

    /// Platform file name of the dynamic library.
    static var libraryFileName: String {
        #if os(macOS)
        "\(libraryBaseName).dylib"
        #else
        "\(libraryBaseName).so"
        #endif
    }
}
