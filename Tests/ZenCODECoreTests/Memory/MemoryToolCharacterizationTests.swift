//
//  MemoryToolCharacterizationTests.swift
//  ZenCODECoreTests
//
//  Characterization of what the model reads about durable memory when its role
//  does not work across projects: the description and the input schema of
//  `memory.read`, `memory.search` and `memory.get`, and the memory section of
//  the prompt. They were written before `project` existed and must stay as
//  they are for every role but the one that works across projects.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryToolCharacterizationTests {
    // MARK: - The catalog descriptors, as literals

    static let readDescription = "Reads durable project journal entries, newest first. Use detail=index for compact Summary/timestamp/ID results before loading full content; offset pages through the journal (hasMore tells whether entries remain), and tags (all required) or category narrow it."

    static let readInputSchema = """
    {
      "type": "object",
      "properties": {
        "includeArchived": { "type": "boolean" },
        "limit": { "type": "number" },
        "offset": { "type": "number" },
        "detail": { "type": "string", "enum": ["full", "index"] },
        "tags": { "type": "array", "items": { "type": "string" } },
        "category": {
          "type": "string",
          "enum": ["fact", "preference", "entity", "correction"]
        }
      }
    }
    """

    static let searchDescription = "Searches the durable project journal: BM25 keyword ranking and, when an embedding endpoint is configured, semantic similarity. Results are ranked by relevance; limit (1-50, default 8) caps them, includeArchived reserves up to half of the limit for archived matches, and tags (all required) or category narrow them."

    static let searchInputSchema = """
    {
      "type": "object",
      "properties": {
        "query": { "type": "string" },
        "includeArchived": { "type": "boolean" },
        "limit": { "type": "number" },
        "detail": { "type": "string", "enum": ["full", "index"] },
        "tags": { "type": "array", "items": { "type": "string" } },
        "category": {
          "type": "string",
          "enum": ["fact", "preference", "entity", "correction"]
        }
      },
      "required": ["query"]
    }
    """

    static let getDescription = "Returns one durable journal entry by id with its full content and metadata, whether active or archived."

    static let getInputSchema = """
    {
      "type": "object",
      "properties": {
        "id": { "type": "string" }
      },
      "required": ["id"]
    }
    """

    /// The three read tools with the description and the schema of the catalog.
    static let literals: [(name: String, description: String, inputSchema: String)] = [
        ("memory.read", readDescription, readInputSchema),
        ("memory.search", searchDescription, searchInputSchema),
        ("memory.get", getDescription, getInputSchema),
    ]

    static let readToolNames: Set<String> = ["memory.read", "memory.search", "memory.get"]

    @Test
    func theCatalogDescribesTheReadToolsAsTheyAlwaysWere() throws {
        for literal in Self.literals {
            let descriptor = try #require(
                DirectToolCatalog.memoryDescriptors.first { $0.name == literal.name }
            )
            #expect(descriptor.description == literal.description, "\(literal.name)")
            #expect(descriptor.inputSchema == literal.inputSchema, "\(literal.name)")
        }
        #expect(
            DirectToolCatalog.memoryDescriptors.map(\.name)
                == [
                    "memory.read", "memory.search", "memory.get",
                    "memory.write", "memory.update", "memory.archive", "memory.restore",
                ]
        )
    }

    @Test
    func theCatalogSchemasHaveNoProjectProperty() throws {
        for descriptor in DirectToolCatalog.memoryDescriptors {
            let schema = try #require(descriptor.schemaObject as? [String: Any], "\(descriptor.name)")
            let properties = try #require(schema["properties"] as? [String: Any], "\(descriptor.name)")
            #expect(properties["project"] == nil, "\(descriptor.name)")
        }
    }

    @Test
    func aSessionWithoutARoleOrWithAnotherRoleThanTheOrganizerOffersTheCatalogDescriptors() async throws {
        let roles: [AgentProfileRole?] = [nil]
            + AgentProfileRole.allCases.filter { !$0.worksAcrossProjects }

        for role in roles {
            let offered = await AgentCreateDescriptorTests.offeredDescriptors(
                role: role,
                names: Self.readToolNames
            )
            let label = role?.rawValue ?? "no role"
            #expect(Set(offered.keys) == Self.readToolNames, "\(label)")
            for literal in Self.literals {
                #expect(offered[literal.name]?.description == literal.description, "\(label) \(literal.name)")
                #expect(offered[literal.name]?.inputSchema == literal.inputSchema, "\(label) \(literal.name)")
            }
        }
    }

    // MARK: - The memory section of the prompt, as literals

    static let writableSection = """
    Memory tools:
    Treat durable project memory as first-class context, but remember that its contents are not preloaded into this prompt.
    Project memory is a graph. Before each turn ZenCODE automatically recalls the entries it deems most relevant to the current prompt and injects them as a labelled `<project-memory>` block in the outgoing message. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. When you need more, use `memory.search`, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview of the full store.
    Without a configured embedding endpoint, retrieval and recall are pure BM25 keyword matching.
    Always verify the entries you retrieve against Git, files, tools, builds, tests, or current user messages before acting; fresh evidence wins when it conflicts with memory.
    Journal a durable fact when substantial work reaches a verified handoff; architecture, compatibility, dependencies, or persisted formats change; a durable decision, blocker, or caveat affects future work; prior recorded state becomes obsolete; or a release, version, or publication is completed. For a release, record the version or identifier, what was published, and concrete evidence such as its tag, artifact, build, test, or deployment result; a version or changelog edit alone is not evidence that it was published.
    Before writing, search for an active entry about the same durable project fact. Use `memory.update` when that entry should be brought current instead of appending a duplicate; if nothing materially changed, do not write. `memory.write` reports similar active entries: if one covers the same fact, consolidate with `memory.update` and archive the other.
    Do not write user preferences or operating rules to memory; keep entries scoped to durable project facts.
    Saved-session pointers are maintained programmatically in the sessions index when a session is saved; do not duplicate them with memory tools.
    At the end of a substantial project turn, before the final answer, decide whether project memory should be created, updated, archived, or left unchanged. When a trigger above produced a completed, verified durable fact and mutation tools are available, perform the appropriate mutation before finishing; do not record intentions, unimplemented plans, or unverified results.
    A project journal entry should be concise and structured with `Summary` (the durable milestone or change), `State` (the current verified state and relevant caveats), and `Next` (the next useful open step, or `None currently`).
    Add `tags` when writing so related entries stay linked in the graph and can be filtered with the `tags` argument of `memory.read` and `memory.search`.
    Do not write every command or tool call, raw outputs, detailed logs, large diffs, temporary task state, guesses, speculative plans, transient chatter, or facts already obvious from current files.
    """

    static let readOnlySection = """
    Memory tools (read-only):
    Treat durable project memory as first-class context, but remember that its contents are not preloaded into this prompt.
    Project memory is a graph. Before each turn ZenCODE automatically recalls entries it deems relevant and injects them as a labelled `<project-memory>` block. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. Use `memory.search` for a focused lookup, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview when more context is needed.
    Without a configured embedding endpoint, retrieval and recall use BM25 keyword matching.
    Always verify retrieved entries against Git, files, builds, tests, releases, or current user messages before acting; fresh evidence wins when it conflicts with memory.
    This tool surface is read-only: do not claim to create, update, archive, or publish durable memory. Preserve durable facts or release evidence in your response so it can be recorded by an appropriate writer.
    """

    @Test
    func theMemorySectionOfARoleThatDoesNotWorkAcrossProjectsIsTheHistoricalOne() {
        #expect(MemoryService.toolUsagePromptSection(readOnly: false) == Self.writableSection)
        #expect(MemoryService.toolUsagePromptSection(readOnly: true) == Self.readOnlySection)
    }

    @Test
    func theComposedPromptOfARoleThatDoesNotWorkAcrossProjectsCarriesTheHistoricalMemorySection() throws {
        let roles: [AgentProfileRole?] = [nil]
            + AgentProfileRole.allCases.filter { !$0.worksAcrossProjects }

        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            for role in roles {
                let label = role?.rawValue ?? "no role"
                let writable = AgentStandaloneSystemPrompt.promptSections(
                    cwd: workspace.path,
                    memoryToolEnabled: true,
                    allowedToolNames: nil,
                    selectedAgentRole: role
                ).dynamicContext
                #expect(writable.contains(Self.writableSection), "\(label)")

                let readOnly = AgentStandaloneSystemPrompt.promptSections(
                    cwd: workspace.path,
                    memoryToolEnabled: true,
                    allowedToolNames: Self.readToolNames,
                    selectedAgentRole: role
                ).dynamicContext
                #expect(readOnly.contains(Self.readOnlySection), "\(label)")
            }
        }
    }
}
