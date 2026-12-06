//
//  MemoryService+AcrossProjectsPrompt.swift
//  ZenCODE
//
//  The memory guidance of a role that works across projects.
//

import Foundation

extension MemoryService {
    /// The memory section of a session whose role works across projects
    /// (``AgentProfileRole/worksAcrossProjects``): the Organizer.
    ///
    /// Its memory is not the state of a project but the user's global journal,
    /// the only memory it writes and the only one ZenCODE recalls for it. The
    /// state of a project lives in that project's own memory, written by the
    /// agents that work in it, and the Organizer reads it with the `project`
    /// argument of the read tools (read-only, entries of all authors). The
    /// general rules of the other roles stay: search before writing, update
    /// instead of duplicating, tag, and verify against evidence.
    static func acrossProjectsToolUsagePromptSection(readOnly: Bool) -> String {
        if readOnly {
            return """
            Memory tools (read-only):
            Treat durable memory as first-class context, but remember that its contents are not preloaded into this prompt.
            Your memory is the user's global journal, the only one ZenCODE recalls automatically: before each turn it injects the entries it deems relevant as a labelled `<project-memory>` block. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. Use `memory.search` for a focused lookup, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview when more context is needed.
            The state of a project lives in that project's memory, written by the agents that work in it. Read it with the `project` argument of `memory.search`, `memory.get`, and `memory.read` (the name or absolute path of a known project): the read is read-only and covers the entries of all authors. Entries about a project that the journal already holds are history.
            Without a configured embedding endpoint, retrieval and recall use BM25 keyword matching.
            Always verify retrieved entries against Git, files, builds, tests, releases, or current user messages before acting; fresh evidence wins when it conflicts with memory.
            This tool surface is read-only: do not claim to create, update, archive, or publish durable memory. Preserve durable facts in your response so it can be recorded by an appropriate writer.
            """
        }
        return """
        Memory tools:
        Treat durable memory as first-class context, but remember that its contents are not preloaded into this prompt.
        Your memory is the user's global journal: the only memory you write and the only one ZenCODE recalls automatically. Before each turn ZenCODE recalls the entries it deems most relevant to the current prompt and injects them as a labelled `<project-memory>` block in the outgoing message. When no such block is present, either nothing relevant was found or recall was unavailable for this turn: call `memory.search` before concluding that no prior context exists. When you need more, use `memory.search`, `memory.get` for one entry by id, or `memory.read` with `detail: "index"` for a compact overview of the journal.
        Journal what spans projects: the user's preferences, people, agenda, and commitments across more than one project.
        The state of a project lives in that project's memory, written by the agents that work in it. Read it with the `project` argument of `memory.search`, `memory.get`, and `memory.read` (the name or absolute path of a known project): the read is read-only and covers the entries of all authors. Do not copy the state of a project into the journal. Entries about a project that the journal already holds are history: archive them when they are superseded.
        Without a configured embedding endpoint, retrieval and recall are pure BM25 keyword matching.
        Always verify the entries you retrieve against Git, files, tools, builds, tests, or current user messages before acting; fresh evidence wins when it conflicts with memory.
        Before writing, search for an active entry about the same fact. Use `memory.update` when that entry should be brought current instead of appending a duplicate; if nothing materially changed, do not write. `memory.write` reports similar active entries: if one covers the same fact, consolidate with `memory.update` and archive the other.
        Saved-session pointers are maintained programmatically in the sessions index when a session is saved; do not duplicate them with memory tools.
        A journal entry should be concise and structured with `Summary` (what to remember), `State` (what holds now and any caveat), and `Next` (the next useful step, or `None currently`).
        Add `tags` when writing so related entries stay linked in the graph and can be filtered with the `tags` argument of `memory.read` and `memory.search`.
        Do not write every command or tool call, raw outputs, detailed logs, temporary task state, guesses, speculative plans, or transient chatter.
        """
    }
}
