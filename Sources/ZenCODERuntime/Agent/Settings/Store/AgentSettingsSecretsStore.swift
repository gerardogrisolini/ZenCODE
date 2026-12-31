//
//  AgentSettingsSecretsStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

import Foundation
import Synchronization
import ToolCore

#if os(macOS)
/// The keychain names a support directory by its path (``KeychainSecretVault``).
private let movedDirectoryRemedy = " On a Mac they belong to the path of the directory: if it was moved or renamed, "
    + "put it back where it was and they are there again."
#else
private let movedDirectoryRemedy = ""
#endif

/// `settings.json` and the secret store of its support directory, read and
/// written as the one set of settings they are.
///
/// The store holds *generations* of secrets, and the file names the one that is
/// in force (``generationKey``). A change of both therefore has one moment, the
/// rename that replaces the file:
///
/// 1. the new generation joins the one in force, and is read back;
/// 2. the file that names it replaces the previous one;
/// 3. the previous generation leaves the store.
///
/// Whoever stops in between, or puts the previous file back, is on the previous
/// generation again. So the journal of a setup restores the secrets by restoring
/// the file, and never contains them. A change of secrets alone, such as the
/// renewal of a token, replaces the generation in force with one write.
///
/// A file that names no generation was written by something that knows nothing
/// of the store: a `zen` that predates it, a backup, the user. Its secrets are
/// then the newer ones, and the store has whatever it lacks. They move to the
/// store before anything else is written, or a crash could leave an old token in
/// the file in front of its renewal in the store. An earlier copy of the file,
/// which names a generation that is gone, gets the ones there are now.
///
/// A file of another computer, or of a configuration that was replaced, gets
/// nothing: the generations of one configuration share the beginning of their
/// id, and those of two are never mixed.
///
/// Every error stops the operation, and the secrets stay in the file in two cases
/// only: the system has no store, or its store refuses them although it never
/// held any for this file, which still has them all. From the first generation in
/// the store on, nothing puts a secret in the file again.
///
/// The caller holds the lock of `SensitiveManifestCoordination`.
struct AgentSettingsSecretsStore {
    /// The additive key of `settings.json`. It is not a secret.
    static let generationKey = "secretsGeneration"
    /// The value that makes the secrets of the file the only ones, whatever the
    /// store holds: an imported backup never mixes with what it replaced.
    static let fileGeneration = "file"

    /// The store of a support directory; tests replace it.
    @TaskLocal static var vault: @Sendable (URL, SecretVaultInteraction) -> any SecretVault = {
        SystemSecretVault.vault(supportDirectoryURL: $0, interaction: $1)
    }

    typealias Object = [String: JSONValue]
    private typealias FileError = AgentSettingsManifestStoreError

    let settingsURL: URL

    init(settingsURL: URL) {
        self.settingsURL = settingsURL.standardizedFileURL
    }

    private var directoryURL: URL { settingsURL.deletingLastPathComponent() }

    /// The store belongs to `settings.json`. A manifest saved elsewhere, under
    /// another name, keeps its secrets.
    private var usesVault: Bool {
        settingsURL.lastPathComponent == AgentSettingsManifestStore.settingsFilename
    }

    // MARK: - The store

    struct Generation: Codable, Sendable {
        /// The id of the configuration, a dot, and an id of its own.
        let id: String
        let secrets: AgentSettingsSecrets

        /// A generation that follows `previous`, or the first one of a new
        /// configuration.
        init(secrets: AgentSettingsSecrets, after previous: Generation?) {
            let configuration = previous.map { Self.configuration(of: $0.id) } ?? UUID().uuidString
            id = "\(configuration).\(UUID().uuidString)"
            self.secrets = secrets
        }

        /// The same generation with other secrets.
        func replacing(_ secrets: AgentSettingsSecrets) -> Generation {
            Generation(id: id, secrets: secrets)
        }

        private init(id: String, secrets: AgentSettingsSecrets) {
            self.id = id
            self.secrets = secrets
        }

        static func configuration(of id: String) -> String {
            String(id.prefix { $0 != "." })
        }
    }

    private struct Block: Codable {
        static let currentVersion = 1

        let version: Int
        /// The oldest first.
        let generations: [Generation]
    }

    private struct BlockHeader: Decodable {
        let version: Int
    }

    enum Holding: Sendable {
        case unsupported(reason: String)
        /// Empty when the store answered that it holds nothing.
        case generations([Generation])
    }

    /// What was read, until the store or the file changes.
    private struct Cached {
        let revision: SecretVaultRevision
        let holding: Holding
        var fileData: Data?
        var manifest: AgentSettingsManifest?
    }

    /// By path of `settings.json`: a process may use several support directories.
    private static let cache = Mutex<[String: Cached]>([:])

    /// What the store holds, and when; `fresh` reads it even if it did not
    /// change.
    private func read(fresh: Bool) throws -> (holding: Holding, revision: SecretVaultRevision) {
        let vault = Self.vault(directoryURL, .forbidden)
        // Before the read: a change in between costs one more read.
        let revision = vault.revision()
        if !fresh, let cached = Self.cache.withLock({ $0[settingsURL.path] }), cached.revision == revision {
            return (cached.holding, revision)
        }
        let holding: Holding
        do {
            switch try vault.read() {
            case .missing:
                holding = .generations([])
            case let .secrets(data):
                holding = .generations(try generations(in: data))
            }
        } catch SecretVaultError.unsupported(let reason) {
            holding = .unsupported(reason: reason)
        } catch let error as SecretVaultError {
            throw AgentSettingsSecretsError(reading: error, settingsURL: settingsURL)
        }
        Self.cache.withLock { $0[settingsURL.path] = Cached(revision: revision, holding: holding) }
        return (holding, revision)
    }

    func holding(fresh: Bool) throws -> Holding {
        try read(fresh: fresh).holding
    }

    private func generations(in data: Data) throws -> [Generation] {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(BlockHeader.self, from: data) else {
            throw AgentSettingsSecretsError.unreadable(settingsURL: settingsURL, "The stored data is damaged.")
        }
        guard header.version == Block.currentVersion else {
            throw AgentSettingsSecretsError.unavailable("A newer ZenCODE saved them: update this one.")
        }
        guard let block = try? decoder.decode(Block.self, from: data) else {
            throw AgentSettingsSecretsError.unreadable(settingsURL: settingsURL, "The stored data is damaged.")
        }
        return block.generations
    }

    /// Replaces what the store holds and reads it back. Nothing leaves the file
    /// before this returned.
    private func store(_ generations: [Generation]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Block(version: Block.currentVersion, generations: generations))
        let vault = Self.vault(directoryURL, .forbidden)
        defer { Self.cache.withLock { $0[settingsURL.path] = nil } }
        do throws(SecretVaultError) {
            try vault.write(data)
            guard try vault.read() == .secrets(data) else {
                throw .failed("what was written is not what is read back")
            }
        } catch {
            throw AgentSettingsSecretsError(saving: error)
        }
    }

    /// The secrets of several generations, the later ones over the earlier.
    private static func union(_ generations: [Generation]) -> AgentSettingsSecrets {
        generations.reduce(AgentSettingsSecrets()) { $1.secrets.merged(over: $0) }
    }

    // MARK: - Reading

    /// The settings of the file and the store together.
    struct Contents {
        let settings: Object
        /// The same as JSON, the bytes of the file while nothing was added.
        let data: Data
        let fileHoldsSecrets: Bool
        /// Whether the file says that its secrets are the only ones
        /// (``AgentSettingsSecretsStore/fileGeneration``).
        let isMarkedAsComplete: Bool
        /// The generation the file names, when the store has it.
        let generation: Generation?
        /// The ones that reading this file again would use.
        let usedGenerations: [Generation]
    }

    /// The settings of the file whose bytes are `data`. `holding` is asked only
    /// when the file does not have everything itself.
    func contents(of data: Data, holding: () throws -> Holding) throws -> Contents {
        var file = try object(in: data)
        let named = usesVault ? file.removeValue(forKey: Self.generationKey)?.stringValue : nil
        let fileHoldsSecrets = !AgentSettingsSecrets.split(file).secrets.isEmpty
        func onlyFile(_ data: Data) -> Contents {
            Contents(
                settings: file, data: data, fileHoldsSecrets: fileHoldsSecrets,
                isMarkedAsComplete: named == Self.fileGeneration, generation: nil, usedGenerations: []
            )
        }
        guard usesVault else { return onlyFile(data) }
        guard named != Self.fileGeneration else { return onlyFile(try encoded(file)) }

        let generations: [Generation]
        switch try holding() {
        case let .unsupported(reason):
            guard named == nil else {
                throw unreadable("They are in the secret store of a system, and this one has none: \(reason).")
            }
            return onlyFile(data)
        case let .generations(held):
            generations = held
        }
        guard !generations.isEmpty else {
            guard named == nil else {
                throw unreadable(
                    "The secret store of the system holds none for this directory, as when it comes from another "
                        + "computer." + movedDirectoryRemedy
                )
            }
            return onlyFile(data)
        }

        if let named, !generations.contains(where: {
            Generation.configuration(of: $0.id) == Generation.configuration(of: named)
        }) {
            throw unreadable(
                "The secret store of the system has those of another configuration for this directory, "
                    + "as when settings.json comes from another computer." + movedDirectoryRemedy
            )
        }
        let generation = generations.last { $0.id == named }
        let secrets = generation?.secrets ?? Self.union(generations)
        let settings = secrets.filling(file, isLinked: generation != nil)
        return Contents(
            settings: settings,
            data: try encoded(settings),
            fileHoldsSecrets: fileHoldsSecrets,
            isMarkedAsComplete: false,
            generation: generation,
            usedGenerations: generation.map { [$0] } ?? generations
        )
    }

    /// The settings with every secret; the bytes of the file where the secrets
    /// are in it.
    func contents() throws -> Contents {
        try contents(of: fileData()) { try holding(fresh: false) }
    }

    /// The settings with every secret, for a copy that must do without the
    /// store; `nil` when the file is such a copy already. A file that cannot be
    /// read next to a store that holds secrets throws, or the copy would lack
    /// them without saying so.
    func completeData() throws -> Data? {
        let fileData = try fileData()
        do {
            let data = try contents(of: fileData) { try holding(fresh: true) }.data
            return data == fileData ? nil : data
        } catch let error as AgentSettingsManifestStoreError {
            if case let .generations(held) = try holding(fresh: false), !held.isEmpty { throw error }
            return nil
        }
    }

    /// The settings of the file alone, for when the store that had their secrets
    /// is lost.
    func manifestWithoutStore() throws -> AgentSettingsManifest {
        let settings = AgentSettingsSecrets.droppingAccountsWithoutTokens(try object(in: fileData()))
        return try manifest(in: encoded(settings))
    }

    /// The secrets the store still has where there is no file, so that saving
    /// one sign-in does not drop the others.
    func manifestOfMissingFile() throws -> AgentSettingsManifest {
        let empty = AgentSettingsManifest(models: [])
        guard usesVault, case let .generations(held) = try holding(fresh: true), !held.isEmpty else {
            return empty
        }
        let settings = try object(in: AgentSettingsManifestStore.encodedData(for: empty))
        return try manifest(in: encoded(Self.union(held).filling(settings, isLinked: false)))
    }

    func manifest(fresh: Bool = false) throws -> AgentSettingsManifest {
        let fileData = try fileData()
        let path = settingsURL.path
        if !fresh, usesVault, let cached = Self.cache.withLock({ $0[path] }),
           let manifest = cached.manifest, cached.fileData == fileData,
           cached.revision == Self.vault(directoryURL, .forbidden).revision() {
            return manifest
        }
        var revision: SecretVaultRevision?
        let contents = try contents(of: fileData) {
            let read = try read(fresh: fresh)
            revision = read.revision
            return read.holding
        }
        let manifest = try manifest(in: contents.data)
        Self.cache.withLock {
            guard let revision, $0[path]?.revision == revision else { return }
            $0[path]?.fileData = fileData
            $0[path]?.manifest = manifest
        }
        return manifest
    }

    private func manifest(in data: Data) throws -> AgentSettingsManifest {
        try SensitiveManifestFile.decode(
            AgentSettingsManifest.self, from: data, of: settingsURL, failure: FileError.self
        )
    }

    private func fileData() throws -> Data {
        try SensitiveManifestFile.data(at: settingsURL, failure: FileError.self)
    }

    private func object(in data: Data) throws -> Object {
        do {
            return try JSONDecoder().decode(Object.self, from: data)
        } catch {
            throw FileError.invalidFile(settingsURL, error)
        }
    }

    private func unreadable(_ reason: String) -> AgentSettingsSecretsError {
        .unreadable(settingsURL: settingsURL, reason)
    }

    private func encoded(_ settings: Object, generation: String? = nil) throws -> Data {
        var settings = settings
        settings[Self.generationKey] = generation.map(JSONValue.string)
        return try JSONValue.object(settings).jsonData(
            outputFormatting: [.prettyPrinted, .withoutEscapingSlashes]
        )
    }

    // MARK: - Writing

    /// What a write starts from, read again from both sides.
    private struct Start {
        /// `nil` when nobody could load the file: it is invalid, or missing.
        let contents: Contents?
        /// What the store holds for this file, `nil` when the system has no
        /// store. Nothing when the file is missing: whoever deleted it expects to
        /// start from nothing, also where the store is not in the directory.
        let generations: [Generation]?
        /// Whether the store answered that it holds nothing. What it holds and is
        /// not in `generations` must be replaced: a file that names no generation
        /// would get it.
        let storeIsEmpty: Bool
        /// Whether the file names a generation of the store: it was moved there
        /// once, whatever the store holds now.
        let fileNamesGeneration: Bool

        /// Whether the secrets of the file were never in the store. A file without
        /// a generation is not enough: a `zen` that predates the store rewrites one
        /// that was moved so, and then the store holds a generation.
        var wasNeverMoved: Bool {
            storeIsEmpty && !fileNamesGeneration && contents?.fileHoldsSecrets == true
        }
    }

    /// `replacingUnreadableSecrets` goes on, with what the file has, where the
    /// store will not give the secrets back. It is a choice of the user. A file
    /// that has all its secrets itself, as an imported backup, needs no choice.
    private func start(replacingUnreadableSecrets: Bool = false) throws -> Start {
        let fileData: Data?
        do {
            fileData = try self.fileData()
        } catch FileError.missingFile {
            fileData = nil
        }
        let key = fileData.flatMap { try? object(in: $0) }?[Self.generationKey]
        let hasEverything = key?.stringValue == Self.fileGeneration
        let fileNamesGeneration = key != nil && !hasEverything

        var generations: [Generation]? = []
        var storeIsEmpty = false
        do {
            if case let .generations(held) = try holding(fresh: true) {
                generations = held
                storeIsEmpty = held.isEmpty
            } else {
                generations = nil
            }
        } catch AgentSettingsSecretsError.unreadable
            where replacingUnreadableSecrets || hasEverything || fileData == nil {
        } catch AgentSettingsSecretsError.undecryptable
            // Without the file too, only the user may give up what can come back.
            where replacingUnreadableSecrets || hasEverything {}

        guard let fileData else {
            return Start(
                contents: nil, generations: generations.map { _ in [] },
                storeIsEmpty: storeIsEmpty, fileNamesGeneration: false
            )
        }
        let found = generations.map(Holding.generations) ?? .unsupported(reason: "")
        do {
            let contents = try contents(of: fileData) { found }
            _ = try manifest(in: contents.data)
            guard !replacingUnreadableSecrets || generations?.isEmpty != false else {
                throw AgentSettingsSecretsError.unavailable(
                    "The secret store gives them again: run `zen --setup` again to keep them."
                )
            }
            return Start(
                contents: contents, generations: generations,
                storeIsEmpty: storeIsEmpty, fileNamesGeneration: fileNamesGeneration
            )
        } catch AgentSettingsSecretsError.unreadable where replacingUnreadableSecrets {
            let file = try encoded(object(in: fileData), generation: Self.fileGeneration)
            return Start(
                contents: try contents(of: file) { found },
                generations: generations,
                storeIsEmpty: storeIsEmpty,
                fileNamesGeneration: fileNamesGeneration
            )
        } catch is AgentSettingsManifestStoreError {
            return Start(
                contents: nil, generations: generations,
                storeIsEmpty: storeIsEmpty, fileNamesGeneration: fileNamesGeneration
            )
        }
    }

    /// A settings file whose secrets are already in the store.
    struct Staged {
        /// The bytes `settings.json` must have for them to be in force.
        let fileData: Data
        /// Drops what is no longer in force. To be called once the file is there
        /// for good; when it does not happen, the next write does it.
        let finish: () -> Void
    }

    private func stage(_ settings: Object, from start: Start) throws -> Staged {
        let held = start.generations ?? []
        // Nobody saw what the store has when the file is invalid, so the new
        // settings cannot mean to drop it.
        let settings = start.contents == nil
            ? Self.union(held).filling(settings, isLinked: false)
            : settings
        let (open, secrets) = AgentSettingsSecrets.split(settings)
        if start.storeIsEmpty, secrets.isEmpty {
            return Staged(fileData: try encoded(open), finish: {})
        }
        if let current = start.contents?.generation, current.secrets == secrets {
            return Staged(fileData: try encoded(open, generation: current.id)) {
                if held.count > 1 { try? store([current]) }
            }
        }
        let used = start.contents?.usedGenerations ?? held
        let new = Generation(secrets: secrets, after: used.last)
        try store(used + [new])
        return Staged(fileData: try encoded(open, generation: new.id)) { try? store([new]) }
    }

    private func replaceFile(with settings: Object, from start: Start) throws {
        let staged = try stage(settings, from: start)
        try SensitiveFilePermissions.writeDurably(staged.fileData, to: settingsURL)
        staged.finish()
    }

    /// Moves to the store the secrets that are in the file, and gives back to
    /// the file what a `zen` that predates the store dropped. Does nothing on a
    /// system without a store. A store that does not take a change is no error
    /// here, since nothing is lost: its refusal is returned when the secrets are
    /// in the file.
    func settle() throws -> AgentSettingsSecretsError? {
        guard usesVault else { return nil }
        let start = try start()
        do {
            try settle(from: start)
        } catch let refusal as AgentSettingsSecretsError {
            guard case .notSaved = refusal else { throw refusal }
            return start.contents?.fileHoldsSecrets == true ? refusal : nil
        }
        return nil
    }

    private func settle(from start: Start) throws {
        guard let held = start.generations, let contents = start.contents else { return }
        if contents.fileHoldsSecrets || (contents.generation == nil && !held.isEmpty) {
            try replaceFile(with: contents.settings, from: start)
        } else if held.count > 1 {
            // Left by an interrupted write.
            try? store(contents.usedGenerations)
        }
    }

    /// Where the secrets of what is saved now go.
    private enum Destination {
        case store(Start)
        /// `generation` is what the file already says about them.
        case file(generation: String?)
    }

    /// Moves the secrets that are in the file to the store before anything else is
    /// written, and returns what the write starts from. They stay in the file on a
    /// system without a store, and as long as a store that never had any refuses
    /// them: every save tries again.
    private func destination(replacingUnreadableSecrets: Bool = false) throws -> Destination {
        let start = try start(replacingUnreadableSecrets: replacingUnreadableSecrets)
        guard start.generations != nil else { return .file(generation: nil) }
        guard let contents = start.contents, contents.fileHoldsSecrets else { return .store(start) }
        do {
            try replaceFile(with: contents.settings, from: start)
        } catch let refusal as AgentSettingsSecretsError {
            guard staysInFile(start, after: refusal) else { throw refusal }
            warnOnce(of: refusal)
            return .file(generation: contents.isMarkedAsComplete ? Self.fileGeneration : nil)
        }
        return .store(try self.start())
    }

    /// Whether the secrets of the file may stay there after the store refused
    /// them. The store is asked again, since a write that failed may still have
    /// left a generation in it.
    private func staysInFile(_ start: Start, after refusal: AgentSettingsSecretsError) -> Bool {
        guard case .notSaved = refusal, start.wasNeverMoved else { return false }
        return switch try? holding(fresh: true) {
        case .unsupported: true
        case let .generations(held): held.isEmpty
        case nil: false
        }
    }

    /// The files whose secrets this process has already said to be in plain text.
    private static let warnedPaths = Mutex<Set<String>>([])

    /// Says once in this process that the store did not take the secrets of the
    /// file, which are therefore still in plain text.
    func warnOnce(
        of refusal: AgentSettingsSecretsError,
        to sink: (String) -> Void = {
            MemorySemanticFallbackDiagnostics.emitVisibleWarning(message: $0, category: .diagnostics)
        }
    ) {
        guard case let .notSaved(reason) = refusal,
              Self.warnedPaths.withLock({ $0.insert(settingsURL.path).inserted }) else { return }
        sink(
            "The API keys and sign-ins could not be saved in the secret store of the system. \(reason) They stay "
                + "in plain text in \(settingsURL.path) until zen can move them: it tries again at every start and save."
        )
    }

    /// Saves the settings `data`, which has every secret in it.
    func save(_ data: Data) throws {
        guard usesVault else {
            return try SensitiveFilePermissions.write(data, to: settingsURL)
        }
        let start: Start
        switch try destination() {
        case let .file(generation):
            return try SensitiveFilePermissions.write(fileData(data, generation: generation), to: settingsURL)
        case let .store(found):
            start = found
        }
        let settings = try object(in: data)
        if let contents = start.contents, let current = contents.generation {
            let (open, secrets) = AgentSettingsSecrets.split(settings)
            if open == AgentSettingsSecrets.split(contents.settings).open {
                if secrets != current.secrets {
                    try store([current.replacing(secrets)])
                }
                return
            }
        }
        try replaceFile(with: settings, from: start)
    }

    /// Prepares the settings `data`, which has every secret in it, for a
    /// transaction that replaces the file itself. The bytes the file has when
    /// this returns, and the ones it is going to have, are both without secrets,
    /// unless those stay in the file (``destination(replacingUnreadableSecrets:)``).
    func stageForTransaction(_ data: Data, replacingUnreadableSecrets: Bool) throws -> Staged {
        guard usesVault else { return Staged(fileData: data, finish: {}) }
        switch try destination(replacingUnreadableSecrets: replacingUnreadableSecrets) {
        case let .file(generation):
            return Staged(fileData: try fileData(data, generation: generation), finish: {})
        case let .store(start):
            return try stage(object(in: data), from: start)
        }
    }

    /// The bytes of a file that keeps its secrets: `data` as it is, or with the
    /// `generation` the file had.
    private func fileData(_ data: Data, generation: String?) throws -> Data {
        guard let generation else { return data }
        return try encoded(object(in: data), generation: generation)
    }

    /// Throws unless new secrets could be saved now. The store proves that it
    /// takes a write by writing what it holds again, also when that is nothing.
    func checkAcceptsWrites() throws {
        guard usesVault else { return }
        let start = try start()
        do {
            try settle(from: start)
        } catch let refusal as AgentSettingsSecretsError {
            guard staysInFile(start, after: refusal) else { throw refusal }
            return
        }
        if case let .generations(held) = try holding(fresh: true) {
            try store(held)
        }
    }

    /// `data` marked as the only source of its secrets. `nil` when it says that
    /// they are in a store, or is not a settings file.
    func markedAsComplete(_ data: Data) -> Data? {
        guard let file = try? object(in: data), file[Self.generationKey] == nil else { return nil }
        return try? encoded(file, generation: Self.fileGeneration)
    }

    /// Deletes the secrets of the store, and returns how to put them back; `nil`
    /// when the store has lost them, or cannot decrypt them: what is deleted
    /// then is gone. What cannot be read for another reason could not be put back
    /// either, so it is not deleted.
    func removeSecrets() throws -> (() throws -> Void)? {
        guard usesVault else { return {} }
        let vault = Self.vault(directoryURL, .forbidden)
        defer { Self.cache.withLock { $0[settingsURL.path] = nil } }
        let previous: SecretVaultContents?
        do throws(SecretVaultError) {
            previous = try vault.read()
        } catch {
            switch error {
            case .unsupported:
                previous = .missing
            case .lost, .undecryptable:
                previous = nil
            case .temporarilyUnavailable, .accessDenied, .failed:
                throw AgentSettingsSecretsError(reading: error, settingsURL: settingsURL)
            }
        }
        do {
            try vault.remove()
        } catch {
            throw AgentSettingsSecretsError(saving: error)
        }
        guard let previous else { return nil }
        return {
            if case let .secrets(data) = previous { try vault.write(data) }
        }
    }

    /// Asks the store for the secrets letting it open a window, and wait for the
    /// user as long as it takes. Never under the manifest lock.
    func requestAccess() {
        do throws(SecretVaultError) {
            _ = try Self.vault(directoryURL, .forbidden).read()
        } catch {
            switch error {
            case .accessDenied, .temporarilyUnavailable:
                // What it still refuses is reported by the next read.
                _ = try? Self.vault(directoryURL, .allowed).read()
            case .unsupported, .lost, .undecryptable, .failed:
                break
            }
        }
    }
}
