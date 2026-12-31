//
//  DS4EngineLibraryVerifier.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Post-build check of a freshly built engine library: `DS4EngineTrust` must
//  allow it, and it must load and report the ABI version this build of ZenCODE
//  was written for.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Loads the library, calls `zencode_ds4_abi_version` and closes the handle
/// again. No model is loaded.
struct DS4EngineDynamicLibraryVerifier {
    private typealias ABIVersionFunction = @convention(c) () -> Int32

    var trust = DS4EngineTrust.current

    /// Loads the library and returns the value of `zencode_ds4_abi_version()`.
    func abiVersion(ofLibraryAt url: URL) throws -> Int32 {
        let handle: UnsafeMutableRawPointer
        do {
            handle = try trust.openLibrary(atPath: url.path)
        } catch let DS4EngineTrustError.loadFailed(reason) {
            throw DS4EngineBuildError.libraryLoadFailed(path: url.path, reason: reason)
        }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "zencode_ds4_abi_version") else {
            throw DS4EngineBuildError.abiSymbolMissing(path: url.path)
        }
        let function = unsafeBitCast(symbol, to: ABIVersionFunction.self)
        return function()
    }
}
