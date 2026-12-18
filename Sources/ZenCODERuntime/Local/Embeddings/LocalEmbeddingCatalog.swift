//
//  LocalEmbeddingCatalog.swift
//  ZenCODE
//
//  The pinned llama.cpp release and the GGUF embedding models that ZenCODE can
//  serve locally for memory embeddings. Nothing here performs I/O: setup uses
//  the catalog to build `llama-server` and download a model into
//  `LocalEmbeddingLayout`, and the runtime uses it to resolve the
//  `memoryEmbedding.local.model` id of `settings.json`.
//

import Foundation

/// A pinned llama.cpp source revision. Only its `llama-server` is used.
package struct LlamaCppRelease: Equatable, Sendable {
    /// Release tag, informational (`v1.2.0`).
    package let tag: String
    /// Full 40-character commit the tag points to; the build checks it out.
    package let commit: String
    /// Git repository the sources are fetched from.
    package let repositoryURL: URL

    package init(tag: String, commit: String, repositoryURL: URL) {
        self.tag = tag
        self.commit = commit
        self.repositoryURL = repositoryURL
    }

    /// The first 12 characters of ``commit``.
    package var shortCommit: String {
        String(commit.prefix(12))
    }

    /// Name of the directory that holds the build of this release:
    /// `<tag>-<commit12>` (for example `v1.2.0-7b923e60af99`).
    package var buildName: String {
        "\(tag)-\(shortCommit)"
    }
}

/// One downloadable GGUF embedding model, pinned to a Hugging Face revision.
package struct LocalEmbeddingModel: Equatable, Sendable, Identifiable {
    /// Stable catalog id persisted in `settings.json` (`memoryEmbedding.local.model`).
    package let id: String
    /// Human-readable name for setup.
    package let displayName: String
    /// Hugging Face repository (`Qwen/Qwen3-Embedding-4B-GGUF`).
    package let repository: String
    /// Full Hugging Face commit the download is pinned to.
    package let revision: String
    /// GGUF file inside the repository.
    package let fileName: String
    /// Exact size of the GGUF file in bytes.
    package let sizeBytes: Int64
    /// Lowercase hex SHA-256 of the GGUF file.
    package let sha256: String
    /// Length of the vectors the model returns.
    package let dimensions: Int

    package init(
        id: String,
        displayName: String,
        repository: String,
        revision: String,
        fileName: String,
        sizeBytes: Int64,
        sha256: String,
        dimensions: Int
    ) {
        self.id = id
        self.displayName = displayName
        self.repository = repository
        self.revision = revision
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.dimensions = dimensions
    }

    /// `https://huggingface.co/<repository>/resolve/<revision>/<fileName>`.
    package var downloadURL: URL {
        // Built from fixed catalog strings that are valid URL path segments.
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(fileName)")!
    }

    /// The identity recorded next to every vector this model produces
    /// (`EmbeddingProvider.modelID`): `<repository>@<revision12>/<fileName>`,
    /// for example `Qwen/Qwen3-Embedding-4B-GGUF@f4602530db1d/Qwen3-Embedding-4B-Q4_K_M.gguf`.
    /// It changes with the repository, the pinned revision or the file, and it
    /// never equals an OpenRouter model id (`qwen/qwen3-embedding-4b`), so
    /// vectors of different origins are never compared.
    package var vectorModelID: String {
        "\(repository)@\(revision.prefix(12))/\(fileName)"
    }
}

/// The local embedding catalog: the llama.cpp release and the models setup
/// offers. The values are pinned; changing one is a deliberate catalog update.
package enum LocalEmbeddingCatalog {
    /// llama.cpp `v1.2.0`, whose `llama-server` flags the launcher uses.
    package static let llamaCpp = LlamaCppRelease(
        tag: "v1.2.0",
        commit: "7b923e60af99239b876f33c192b736623ab573cf",
        repositoryURL: URL(string: "https://github.com/ggml-org/llama.cpp.git")!
    )

    /// Id of the model setup proposes first.
    package static let defaultModelID = "qwen3-embedding-4b"

    /// Qwen3-Embedding-4B, Q4_K_M quantization (default).
    package static let qwen3Embedding4B = LocalEmbeddingModel(
        id: "qwen3-embedding-4b",
        displayName: "Qwen3-Embedding-4B (Q4_K_M)",
        repository: "Qwen/Qwen3-Embedding-4B-GGUF",
        revision: "f4602530db1d980e16da9d7d3a70294cf5c190be",
        fileName: "Qwen3-Embedding-4B-Q4_K_M.gguf",
        sizeBytes: 2_496_703_776,
        sha256: "2b0cf8f17b4c723c27303015383c27ec4bf2d8314bb677d05e920dd70bb0f16b",
        dimensions: 2_560
    )

    /// Qwen3-Embedding-0.6B, Q8_0 quantization (smaller and faster).
    package static let qwen3Embedding0_6B = LocalEmbeddingModel(
        id: "qwen3-embedding-0.6b",
        displayName: "Qwen3-Embedding-0.6B (Q8_0)",
        repository: "Qwen/Qwen3-Embedding-0.6B-GGUF",
        revision: "370f27d7550e0def9b39c1f16d3fbaa13aa67728",
        fileName: "Qwen3-Embedding-0.6B-Q8_0.gguf",
        sizeBytes: 639_150_592,
        sha256: "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439",
        dimensions: 1_024
    )

    /// Every model, default first.
    package static let models: [LocalEmbeddingModel] = [qwen3Embedding4B, qwen3Embedding0_6B]

    /// The default model.
    package static var defaultModel: LocalEmbeddingModel {
        qwen3Embedding4B
    }

    /// The model with catalog id `id` (trimmed, exact match), or `nil` for an
    /// unknown or missing id, which the runtime resolves to BM25.
    package static func model(id: String?) -> LocalEmbeddingModel? {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        return models.first { $0.id == id }
    }
}
