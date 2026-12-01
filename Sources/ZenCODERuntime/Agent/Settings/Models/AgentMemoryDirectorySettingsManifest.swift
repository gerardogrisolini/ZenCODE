//
//  AgentMemoryDirectorySettingsManifest.swift
//  ZenCODE
//
//  Shared memory-directory configuration persisted in `settings.json`: the
//  directory used by every installation that shares the memory graph, and the
//  optional stable identifier of this installation inside it.
//

import Foundation
import ToolCore

/// Shared memory-directory configuration persisted in `settings.json` under
/// the `memory` key.
///
/// - ``directory`` is the path of the memory directory shared by several
///   installations (for example a folder kept in sync by an external tool).
///   It is trimmed on both decode and initialization. A blank or absent value
///   decodes to an unconfigured value that ``AgentSettingsManifest`` drops,
///   exactly like an invalid `memoryEmbedding`, so the rest of the manifest
///   stays valid instead of failing the decode.
/// - ``deviceId`` is an optional stable identifier of this installation inside
///   the shared directory, so writers running on different machines can be
///   told apart. It is trimmed, a blank value collapses to `nil`, and the key
///   is omitted when absent, so hand-written `"deviceId": ""` entries never
///   persist.
///
/// The field is additive and optional: manifests written before the key
/// existed decode with `memory == nil` and encode again without it, and the
/// manifest ``version`` stays unchanged.
public struct AgentMemoryDirectorySettingsManifest: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case directory
        case deviceId
    }

    /// The normalized path of the shared memory directory.
    public let directory: String
    /// Optional stable identifier of this installation inside the shared
    /// directory; `nil` when no device was chosen.
    public let deviceId: String?

    /// Creates a value from `directory`, trimming surrounding whitespace. A
    /// blank directory is retained only by this direct initializer so callers
    /// can surface their own validation error; `AgentSettingsManifest` drops
    /// it, and decoding turns a blank or missing directory into the same
    /// unconfigured value instead of failing. `deviceId` is trimmed and
    /// collapses to `nil` when blank.
    public init(directory: String, deviceId: String? = nil) {
        self.directory = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceId = deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A blank or missing directory decodes to an unconfigured value, which
        // `AgentSettingsManifest` drops like an invalid `memoryEmbedding`, so
        // the rest of the manifest stays valid; only a wrong JSON type fails.
        self.directory = try container.decodeIfPresent(String.self, forKey: .directory)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.deviceId = try container.decodeIfPresent(String.self, forKey: .deviceId)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(directory, forKey: .directory)
        try container.encodeIfPresent(deviceId, forKey: .deviceId)
    }

    /// `true` when a non-blank shared directory is configured.
    public var isConfigured: Bool {
        !directory.isEmpty
    }
}
