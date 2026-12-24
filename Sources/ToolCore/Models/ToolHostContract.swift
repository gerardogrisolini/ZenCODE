import Foundation

/// What a tool declares to the host that runs it, beyond its name, schema, and
/// presentation: whether the host must ask the feature before each call, what
/// the call does to the workspace, which files it touches, and whether it is a
/// source of live frames.
///
/// The host knows only this contract, never the tool. Every field is optional
/// and additive: an absent field has the default documented on it and is not
/// encoded, and a value this version does not recognize falls back to a
/// conservative one instead of failing the tool list that carries it.
public nonisolated struct ToolHostContract: Codable, Hashable, Sendable {
    /// The host must obtain the feature's preflight before every call, and must
    /// not run a call whose preflight failed. A value that is present but is not
    /// a Boolean decodes as `true`.
    public let requiresPreflight: Bool
    /// `nil` means unknown: the call may change the workspace.
    public let effect: ToolHostEffect?
    /// `nil` means the tool declares nothing about files.
    public let fileAccess: ToolFileAccess?
    /// Non-nil when the tool is a source of live frames for the model.
    public let liveFrames: ToolLiveFrameSource?

    private enum CodingKeys: String, CodingKey {
        case requiresPreflight, effect, fileAccess, liveFrames
    }

    public init(
        requiresPreflight: Bool = false,
        effect: ToolHostEffect? = nil,
        fileAccess: ToolFileAccess? = nil,
        liveFrames: ToolLiveFrameSource? = nil
    ) {
        self.requiresPreflight = requiresPreflight
        self.effect = effect
        self.fileAccess = fileAccess
        self.liveFrames = liveFrames
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.requiresPreflight = container.hasValue(forKey: .requiresPreflight)
            && (container.lenient(Bool.self, forKey: .requiresPreflight) ?? true)
        self.effect = container.lenient(String.self, forKey: .effect).flatMap(ToolHostEffect.init)
        self.fileAccess = container.lenient(ToolFileAccess.self, forKey: .fileAccess)
        self.liveFrames = container.lenient(ToolLiveFrameSource.self, forKey: .liveFrames)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if requiresPreflight {
            try container.encode(requiresPreflight, forKey: .requiresPreflight)
        }
        try container.encodeIfPresent(effect, forKey: .effect)
        try container.encodeIfPresent(fileAccess, forKey: .fileAccess)
        try container.encodeIfPresent(liveFrames, forKey: .liveFrames)
    }
}

/// What a call does to the workspace, when the tool can promise it.
public nonisolated enum ToolHostEffect: String, Codable, Hashable, Sendable {
    /// The call only reads the workspace.
    case observation
    /// The call is a build or a test whose outcome is structured evidence.
    case verification
}

/// Which project files a call touches, and which arguments name them.
public nonisolated struct ToolFileAccess: Codable, Hashable, Sendable {
    /// `nil`: the tool does not edit project files. Empty: every call edits
    /// them. Otherwise a call edits them only when every listed Boolean argument
    /// is true. A value that is present but is not a list of strings decodes as
    /// empty, so the call counts as an edit.
    public let editsFilesWhen: [String]?
    /// The arguments that name files. `nil`: the host looks at the argument
    /// names it already knows. A list with an entry that cannot be read decodes
    /// as `nil`.
    public let locations: [ToolPathArgument]?

    private enum CodingKeys: String, CodingKey {
        case editsFilesWhen, locations
    }

    public init(editsFilesWhen: [String]? = nil, locations: [ToolPathArgument]? = nil) {
        self.editsFilesWhen = editsFilesWhen
        self.locations = locations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.editsFilesWhen = container.hasValue(forKey: .editsFilesWhen)
            ? container.lenient([String].self, forKey: .editsFilesWhen) ?? []
            : nil
        self.locations = container.lenient([ToolPathArgument].self, forKey: .locations)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(editsFilesWhen, forKey: .editsFilesWhen)
        try container.encodeIfPresent(locations, forKey: .locations)
    }
}

/// One role an argument plays in naming files, such as "the source path".
public nonisolated struct ToolPathArgument: Codable, Hashable, Sendable {
    public enum Style: String, Codable, Hashable, Sendable {
        /// A file path, resolved the way the host resolves every path argument.
        case path
        /// A Git pathspec: taken literally, without `~` expansion or trimming,
        /// and ignored when it names a collection of files instead of one.
        case pathspec
    }

    /// The accepted spellings of the argument: the first one present wins. Its
    /// value is a string or an array of strings.
    public let keys: [String]
    /// Defaults to `.path`, which is also what an unknown style decodes as.
    public let style: Style
    /// The argument that holds the base directory of relative values, if any.
    public let baseKey: String?

    private enum CodingKeys: String, CodingKey {
        case keys, style, baseKey
    }

    public init(keys: [String], style: Style = .path, baseKey: String? = nil) {
        self.keys = keys
        self.style = style
        self.baseKey = baseKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.keys = try container.decode([String].self, forKey: .keys)
        self.style = container.lenient(String.self, forKey: .style).flatMap(Style.init) ?? .path
        self.baseKey = container.lenient(String.self, forKey: .baseKey)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(keys, forKey: .keys)
        if style != .path {
            try container.encode(style, forKey: .style)
        }
        try container.encodeIfPresent(baseKey, forKey: .baseKey)
    }
}

/// Declares that a tool streams frames to the model.
///
/// Such a tool takes an `action` argument (`start`, `status`, or `stop`),
/// answers with a Boolean `streaming` field, and emits `screen.frame` and
/// `screen.ended` events. The texts are the feature's own words for the model:
/// the host shows them and never writes a tool name itself. It puts each one on
/// a single line of a text of its own, and cuts it at 1,000 characters.
public nonisolated struct ToolLiveFrameSource: Codable, Hashable, Sendable {
    /// How to use the frames, given to the model along with them: whole
    /// sentences, one more item of the list of the host. `nil`: only what the
    /// host says about any shared screen.
    public let guidance: String?
    /// What to do when the latest frame is older than the last action: whole
    /// sentences, in place of a generic one that asks to verify the real state.
    public let staleFrameHint: String?
    /// What to do instead when the model cannot receive frames: a clause with
    /// its final period, which follows "Do not retry `start` with this model; ".
    public let unsupportedModelHint: String?

    private enum CodingKeys: String, CodingKey {
        case guidance, staleFrameHint, unsupportedModelHint
    }

    public init(
        guidance: String? = nil,
        staleFrameHint: String? = nil,
        unsupportedModelHint: String? = nil
    ) {
        self.guidance = guidance
        self.staleFrameHint = staleFrameHint
        self.unsupportedModelHint = unsupportedModelHint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.guidance = container.lenient(String.self, forKey: .guidance)
        self.staleFrameHint = container.lenient(String.self, forKey: .staleFrameHint)
        self.unsupportedModelHint = container.lenient(String.self, forKey: .unsupportedModelHint)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(guidance, forKey: .guidance)
        try container.encodeIfPresent(staleFrameHint, forKey: .staleFrameHint)
        try container.encodeIfPresent(unsupportedModelHint, forKey: .unsupportedModelHint)
    }
}

package extension KeyedDecodingContainer {
    /// The contract of a tool under `key`, read this way by every descriptor and
    /// manifest: `nil` when there is none, and one that requires a preflight when
    /// the value is not an object. The tool declared something the host cannot
    /// read, so its feature must answer for every call, and the list that
    /// carries the tool still decodes.
    nonisolated func hostContract(forKey key: Key) -> ToolHostContract? {
        guard hasValue(forKey: key) else { return nil }
        return lenient(ToolHostContract.self, forKey: key) ?? ToolHostContract(requiresPreflight: true)
    }
}

private extension KeyedDecodingContainer {
    /// Whether `key` is present with a value other than `null`.
    nonisolated func hasValue(forKey key: Key) -> Bool {
        contains(key) && (try? decodeNil(forKey: key)) != true
    }

    /// The value of `key`, or `nil` when it is absent or not a `Value`.
    nonisolated func lenient<Value: Decodable>(_ type: Value.Type, forKey key: Key) -> Value? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
