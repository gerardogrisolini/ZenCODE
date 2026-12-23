//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

protocol MemoryPersistence: Sendable {
    func load() async throws -> MemoryGraph
    func save(_ graph: MemoryGraph) async throws
}

/// Optional stronger persistence contract for stores shared by independent
/// ZenCODE processes. The closure is deliberately synchronous: it executes
/// while the durable store's exclusive lock is held, so loading, mutation and
/// atomic replacement form one read-modify-write transaction.
///
/// `initialGraph` seeds a store that has never held a durable graph. A durable
/// graph that existed and is gone was deleted: it must not be seeded again.
protocol MemoryTransactionalPersistence: MemoryPersistence {
    func transaction<T: Sendable>(
        initialGraph: MemoryGraph?,
        _ body: @Sendable (inout MemoryGraph) throws -> T
    ) async throws -> (result: T, graph: MemoryGraph, didChange: Bool)
}

/// A persistence that can refresh an already-open engine without performing
/// the permission hardening and other ownership work associated with `load()`.
/// This contract is intentionally separate: only implementations that can
/// guarantee a side-effect-free reload participate in fresh store reads.
protocol MemoryReadOnlyReloadPersistence: MemoryTransactionalPersistence {
    func reloadReadOnly() async throws -> MemoryGraph
}

enum MemoryPersistenceError: Error, Sendable, Equatable {
    /// The graph file was written by a newer engine than this build supports.
    /// The file is rejected and left byte-identical on disk.
    case unsupportedGraphVersion(UInt32)
}

package actor JSONMemoryPersistence: MemoryReadOnlyReloadPersistence {
    public let url: URL

    /// The private serial queue every isolated method runs on. `flock(LOCK_EX)`
    /// and the synchronous reads and writes below block their thread, possibly
    /// for as long as another process holds the graph lock; on this executor
    /// that thread is a dispatch thread instead of a cooperative-pool worker.
    /// See `MemoryPersistenceSerialExecutor` for the trade-offs.
    private let executor = MemoryPersistenceSerialExecutor(label: "zencode.memory.persistence")

    package nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    /// Highest `graph_version` this persistence accepts. Always the current
    /// version in production; a test lowers it to play an older build.
    private let supportedGraphVersion: UInt32

    /// Identity of the file an in-memory decode was taken from. The graph is
    /// only ever published by renaming a freshly written staging file, so a
    /// changed graph always changes the inode; size and modification time
    /// additionally cover a foreign writer that rewrote the inode in place.
    struct FileIdentity: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modificationNanoseconds: Int64
    }

    /// Identity of what a graph is decoded from: the JSON and, when it exists,
    /// the vectors file next to it.
    struct StoreIdentity: Equatable, Sendable {
        let graph: FileIdentity
        let vectors: FileIdentity?
    }

    /// The last decoded graph and the identity of the files it came from.
    /// Every read path reuses it while both files are unchanged, so a large
    /// graph is decoded once per change instead of once per read, recall or
    /// transaction; a publish re-primes it from the bytes it just wrote. The
    /// cache only ever shortcuts the decode: what a read returns is exactly
    /// what decoding the current files would return.
    private var cached: (identity: StoreIdentity, graph: MemoryGraph)?

    /// The vectors file as this persistence last read or wrote it: its
    /// identity and its exact bytes. A save rewrites the file only when the
    /// bytes it would write differ, or when the file on disk is no longer the
    /// one recorded here, so a save that changes no vector leaves it alone.
    private var knownVectors: (identity: FileIdentity, data: Data)?

    /// Whether this persistence has ever read or published the graph file. From
    /// then on a missing file means that the graph was deleted, here or by
    /// another process, and no longer that it was never saved.
    private var hasSeenDurableGraph = false

    /// Number of graphs decoded from disk. Test seam only.
    private(set) var diskDecodeCount = 0

    /// Number of times the vectors file was published. Test seam only.
    private(set) var vectorsPublishCount = 0

    /// Runs after the vectors file is published and before the JSON is.
    /// Test seam only: a throwing hook interrupts a save between the two.
    private var afterVectorsPublish: (@Sendable () throws -> Void)?

    public init(url: URL) {
        self.url = url
        self.supportedGraphVersion = MemoryGraph.currentGraphVersion
    }

    init(url: URL, supportedGraphVersion: UInt32) {
        self.url = url
        self.supportedGraphVersion = supportedGraphVersion
    }

    func setAfterVectorsPublishHook(_ hook: (@Sendable () throws -> Void)?) {
        afterVectorsPublish = hook
    }

    /// `<graph>.vectors`, the binary vectors file of the graph at `url`.
    package static func vectorsURL(forGraphAt url: URL) -> URL {
        url.appendingPathExtension("vectors")
    }

    /// The cleanup backup of the graph at `url`: `<graph>.bak` for the JSON and
    /// `<graph>.vectors.bak` for the vectors file.
    package static func backupURLs(forGraphAt url: URL) -> (graph: URL, vectors: URL) {
        (url.appendingPathExtension("bak"), vectorsURL(forGraphAt: url).appendingPathExtension("bak"))
    }

    nonisolated var vectorsURL: URL {
        Self.vectorsURL(forGraphAt: url)
    }

    public func load() async throws -> MemoryGraph {
        // Opening is the moment a pre-existing store becomes this process's
        // responsibility, so it is also where a graph, lock or directory left
        // group/other-readable by an older build (or a permissive umask) is
        // tightened. Best effort on purpose: a read must not start failing
        // because the mode of a file owned by another user cannot be changed.
        Self.hardenExistingItems(graphURL: url, lockURL: lockURL, vectorsURL: vectorsURL)
        return try loadSynchronously()
    }

    /// Reloads the graph without chmod, directory creation, lock creation or
    /// any other filesystem mutation. Opening retains the hardening behavior in
    /// `load()`; request-time freshness is a strictly read-only operation.
    func reloadReadOnly() async throws -> MemoryGraph {
        try loadSynchronously()
    }

    public func save(_ graph: MemoryGraph) async throws {
        try withExclusiveFileLock {
            try saveSynchronously(graph)
        }
    }

    /// Performs a full transaction while holding a separate, stable lock file.
    /// Locking `url` itself would be ineffective because `Data.WritingOptions.atomic`
    /// replaces that inode on every save. The adjacent lock inode is never
    /// replaced while its directory exists, so `flock` coordinates macOS and
    /// Linux processes correctly; a lock deleted with its directory is noticed
    /// by `withExclusiveFileLock`.
    ///
    /// A graph this persistence has seen and that is now missing was deleted. The
    /// caller's `initialGraph` still holds its entries, so it is ignored and the
    /// body runs on an empty graph. If the body adds no entry (a flush of recall
    /// maintenance, whose entries are gone, only moves counters) nothing is
    /// published, and the deleted directory is not left behind again.
    public func transaction<T: Sendable>(
        initialGraph: MemoryGraph? = nil,
        _ body: @Sendable (inout MemoryGraph) throws -> T
    ) async throws -> (result: T, graph: MemoryGraph, didChange: Bool) {
        try withExclusiveFileLock {
            // An initial graph can live only in the engine until its first
            // mutation. Seed only a file that never existed; once any process has
            // committed, always reload that durable graph under this lock.
            let fileExists = FileManager.default.fileExists(atPath: url.path)
            let wasDeleted = !fileExists && hasSeenDurableGraph
            var published = false
            defer {
                if wasDeleted, !published { removeDirectoryHoldingOnlyTheLock() }
            }
            var graph: MemoryGraph
            if fileExists {
                graph = try loadSynchronously()
            } else if wasDeleted {
                forgetDurableCopies()
                graph = MemoryGraph()
            } else {
                graph = initialGraph ?? MemoryGraph()
            }
            let original = graph
            let result = try body(&graph)
            if wasDeleted, graph.memories.isEmpty {
                return (result, original, false)
            }
            let didChange = graph != original
            if didChange {
                // Last controllable boundary before the graph becomes durable.
                // The body may have run long (revalidation, replay of pending
                // recall maintenance) and its caller's deadline may have passed
                // in the meantime; publishing here would make an abandoned turn
                // durable. Throwing *before* the write keeps the transaction
                // all-or-nothing: nothing is written and the caller's in-memory
                // state is left untouched. Nothing failable follows the JSON
                // publish, which is the commit point.
                try Task.checkCancellation()
                try saveSynchronously(graph)
                published = true
            }
            return (result, graph, didChange)
        }
    }

    /// Drops the decoded graph and the vectors bytes of a graph that no longer
    /// exists on disk.
    func forgetDurableCopies() {
        cached = nil
        knownVectors = nil
    }

    var lockURL: URL {
        url.appendingPathExtension("lock")
    }

    /// Attempts of an unlocked read when a publish lands while it reads. Under
    /// the lock nothing can publish, so the first attempt always holds.
    private static let readAttempts = 3

    private func loadSynchronously() throws -> MemoryGraph {
        var attempt = 1
        while true {
            guard let graphIdentity = try Self.identity(ofFileAt: url.path) else {
                // No file: nothing to decode and nothing worth keeping.
                cached = nil
                return MemoryGraph()
            }
            hasSeenDurableGraph = true
            let before = StoreIdentity(
                graph: graphIdentity,
                vectors: Self.identityIfPresent(ofFileAt: vectorsURL.path)
            )
            if let cached, cached.identity == before {
                return cached.graph
            }
            let data = try Data(contentsOf: url)
            diskDecodeCount += 1
            // The vectors file is read only for a graph that keeps its vectors
            // there. A missing or unreadable one loads the graph without
            // vectors: retrieval falls back to BM25 and the next save rewrites it.
            var vectorsRead = false
            var vectorsData: Data?
            let vectorsURL = vectorsURL
            let graph = try decodeGraph(data) {
                vectorsRead = true
                vectorsData = before.vectors == nil ? nil : try? Data(contentsOf: vectorsURL)
                return vectorsData
            }
            // A publish between the identity check and the reads would pair
            // one save's files with another's identities. Keep the result only
            // when neither file changed across the reads; under the lock they
            // never do, while an unlocked read tries again. Whatever pair it
            // ends up with, the fingerprints only ever drop vectors.
            let unchanged = Self.identityIfPresent(ofFileAt: url.path) == before.graph
                && Self.identityIfPresent(ofFileAt: vectorsURL.path) == before.vectors
            if unchanged {
                cached = (before, graph)
                if vectorsRead {
                    if let vectorsIdentity = before.vectors, let vectorsData {
                        knownVectors = (vectorsIdentity, vectorsData)
                    } else if before.vectors == nil {
                        knownVectors = nil
                    }
                }
                return graph
            }
            cached = nil
            guard attempt < Self.readAttempts else { return graph }
            attempt += 1
        }
    }

    private static func identityIfPresent(ofFileAt path: String) -> FileIdentity? {
        (try? identity(ofFileAt: path)) ?? nil
    }

    /// `nil` when no file exists at `path`. Read through `attributesOfItem`,
    /// which reports device, inode, size and the nanosecond modification time
    /// on Darwin and Linux without naming `struct stat`, whose defining Clang
    /// module is not stable under `MemberImportVisibility` on Linux.
    private static func identity(ofFileAt path: String) throws -> FileIdentity? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else { return nil }
        let attributes = try fileManager.attributesOfItem(atPath: path)
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return FileIdentity(
            device: (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
            size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modificationNanoseconds: Int64((modified * 1_000_000_000).rounded())
        )
    }

    /// Decodes a persisted graph without writing it. Both ordinary loads and
    /// locked transactions use this single path, preserving future-version
    /// rejection and lazy in-memory normalization identically. `vectors` is
    /// called only for a graph whose vectors live in the vectors file (version
    /// 4 and later) and returns that file's bytes, or `nil` when it is absent
    /// or unreadable.
    private func decodeGraph(_ data: Data, vectors: () -> Data?) throws -> MemoryGraph {
        // Reject future formats before attempting a full decode: the schema may
        // have changed in ways this build cannot interpret. This path never
        // writes, so rejecting here keeps the file byte-identical.
        let envelopeDecoder = JSONDecoder()
        envelopeDecoder.keyDecodingStrategy = .convertFromSnakeCase
        if let envelope = try? envelopeDecoder.decode(GraphVersionEnvelope.self, from: data),
           let version = envelope.graphVersion,
           version > supportedGraphVersion {
            throw MemoryPersistenceError.unsupportedGraphVersion(version)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = MemoryJSONDateCoding.decodingStrategy()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var graph = try decoder.decode(MemoryGraph.self, from: data)
        graph.rebuildReverseEdges()

        if graph.graphVersion >= MemoryGraph.separateVectorsGraphVersion {
            // This JSON carries no vectors by contract; an inline one would not
            // be covered by a fingerprint, so only the vectors file counts. A
            // missing, corrupt or unknown-version file yields no vectors at all,
            // a mismatching record no vector for its entry.
            for (id, entry) in graph.memories where entry.embedding != nil {
                graph.memories[id]?.embedding = nil
            }
            if let vectorsData = vectors(), let records = MemoryVectorFile.decode(vectorsData) {
                MemoryVectorFile.attach(records, to: &graph)
            }
        }

        // Older versions (or files without an explicit version) are decoded by
        // the current schema: every newer field is optional with a contract
        // default (`scope` -> `.project`, `active` -> `true`, ...), and their
        // inline vectors are already held at the stored precision. Normalize
        // the in-memory version to the current one so the next save writes the
        // current format; the on-disk files are only rewritten by an explicit
        // save, never by loading.
        if graph.graphVersion < MemoryGraph.currentGraphVersion {
            graph.graphVersion = MemoryGraph.currentGraphVersion
        }
        return graph
    }

    /// The persisted JSON of a graph: ISO-8601 dates with a nanosecond
    /// fraction, snake_case keys, sorted and pretty-printed, and no vectors
    /// (they go to the vectors file, `MemoryVectorFile.encode`). The single
    /// place that configures the encoder, shared by saves and backups.
    static func encodeGraph(_ graph: MemoryGraph) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = MemoryJSONDateCoding.encodingStrategy()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(graph)
    }

    /// Writes `graph` in the persisted format to its backup pair
    /// (`backupURLs(forGraphAt:)`) through the same owner-only staging files
    /// and `rename` as a save, vectors first: an existing copy is replaced
    /// atomically and a partial file is never visible. Restoring copies both
    /// files over the live ones; copying only the JSON is safe as well, since a
    /// stale vectors file can only leave entries without a vector. Touches
    /// neither the store's reload cache nor its lock, so it is meant for a
    /// caller that already holds the transaction (a copy taken before the
    /// graph is changed).
    static func writeBackup(of graph: MemoryGraph, forGraphAt url: URL) throws {
        let backup = backupURLs(forGraphAt: url)
        let vectorsData = try MemoryVectorFile.encode(graph)
        let graphData = try encodeGraph(graph)
        _ = try publishPrivately(vectorsData, to: backup.vectors)
        _ = try publishPrivately(graphData, to: backup.graph, checkingCancellation: false)
    }

    /// Publishes `graph`. The caller holds the lock, which prepared the
    /// directory: it is not created again here, so a directory removed by hand
    /// during a transaction fails the save instead of coming back with its data.
    private func saveSynchronously(_ graph: MemoryGraph) throws {
        let vectorsData = try MemoryVectorFile.encode(graph)
        let graphData = try Self.encodeGraph(graph)
        // The vectors file first, then the JSON. Whatever a crash or an unlocked
        // reader sees in between, an old JSON with new vectors or the reverse,
        // a vector is only given to an entry whose content and model match its
        // fingerprint, so at worst some entries lack a vector until the next
        // save or a re-embedding. The vectors file is rewritten only when its
        // bytes would change, so a save that changes no vector leaves it alone.
        let vectorsIdentity: FileIdentity
        let publishedVectors: Bool
        if let known = knownVectors,
           known.data == vectorsData,
           Self.identityIfPresent(ofFileAt: vectorsURL.path) == known.identity {
            vectorsIdentity = known.identity
            publishedVectors = false
        } else {
            vectorsIdentity = try Self.publishPrivately(vectorsData, to: vectorsURL)
            knownVectors = (vectorsIdentity, vectorsData)
            vectorsPublishCount += 1
            publishedVectors = true
        }
        try afterVectorsPublish?()
        // Once new vectors are visible, finishing beats stopping halfway: a
        // cancellation observed now no longer prevents the JSON from following.
        let graphIdentity = try Self.publishPrivately(
            graphData,
            to: url,
            checkingCancellation: !publishedVectors
        )
        hasSeenDurableGraph = true
        // Re-prime from the bytes just published, so the next read — typically
        // the next turn's recall — pays no decode. Decoding what this build has
        // just encoded cannot fail; should it ever, the cache is dropped rather
        // than reporting an error for an already-durable graph.
        if let published = try? decodeGraph(graphData, vectors: { vectorsData }) {
            cached = (StoreIdentity(graph: graphIdentity, vectors: vectorsIdentity), published)
        } else {
            cached = nil
        }
    }

    /// Installs `data` at `url` through an owner-only staging file and returns
    /// the identity of the published inode.
    ///
    /// `Data.WritingOptions.atomic` also stages and renames, but it creates the
    /// staged file with the process umask and replaces the inode, so the graph
    /// exists — however briefly — with whatever mode the umask allowed, and the
    /// mode can only be corrected *after* the content is already published.
    /// Staging by hand makes the file private *before* a single byte of graph
    /// content is written and publishes it with `rename`, which is atomic within
    /// the directory. `rename` is the commit point and nothing failable follows
    /// it, so this never reports an error for an already-durable graph. The
    /// identity is taken from the private staging file before the rename,
    /// which preserves it: it is the published inode's identity whatever
    /// another writer does afterwards. `checkingCancellation` is false only for
    /// the second file of a pair whose first file is already published.
    static func publishPrivately(
        _ data: Data,
        to url: URL,
        checkingCancellation: Bool = true
    ) throws -> FileIdentity {
        let directory = url.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(
            ".\(url.lastPathComponent).\(UUID().uuidString).staging"
        )
        let descriptor = open(staging.path, O_CREAT | O_WRONLY | O_TRUNC | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw errnoError() }
        var published = false
        defer {
            if !published { try? FileManager.default.removeItem(at: staging) }
        }
        let publishedIdentity: FileIdentity
        do {
            // `open`'s mode argument is masked by the umask, which can only
            // clear bits — never add them — but an inherited restrictive umask
            // would otherwise make the published mode unpredictable. Pin it
            // while the file is still empty.
            guard fchmod(descriptor, 0o600) == 0 else { throw errnoError() }
            try writeFully(data, to: descriptor)
            guard fsync(descriptor) == 0 else { throw errnoError() }
        } catch {
            _ = close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw errnoError() }
        guard let stagedIdentity = try identity(ofFileAt: staging.path) else {
            throw POSIXError(.ENOENT)
        }
        publishedIdentity = stagedIdentity
        // `rename` publishes the completed private staging inode. Check as
        // close to that commit point as possible so a cancellation observed
        // after I/O never makes an abandoned operation visible.
        if checkingCancellation {
            try Task.checkCancellation()
        }
        guard rename(staging.path, url.path) == 0 else { throw errnoError() }
        published = true
        return publishedIdentity
    }

    private static func writeFully(_ data: Data, to descriptor: Int32) throws {
        guard !data.isEmpty else { return }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base.advanced(by: offset), buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw errnoError()
                }
                offset += written
            }
        }
    }

    /// Creates the graph directory owner-only, or tightens an existing one.
    static func prepareOwnerOnlyDirectory(_ directory: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            return
        }
        restrictIfPermissive(directory, to: 0o700)
    }

    /// Tightens whatever already exists, without ever widening a mode.
    ///
    /// Used on the read paths (`load`) and when the lock is taken, so a store
    /// created by an older build stops being group/other-readable at the first
    /// touch instead of only at the first write.
    private static func hardenExistingItems(graphURL: URL, lockURL: URL, vectorsURL: URL) {
        let directory = graphURL.deletingLastPathComponent()
        restrictIfPermissive(directory, to: 0o700)
        restrictIfPermissive(graphURL, to: 0o600)
        restrictIfPermissive(vectorsURL, to: 0o600)
        restrictIfPermissive(lockURL, to: 0o600)
    }
}
