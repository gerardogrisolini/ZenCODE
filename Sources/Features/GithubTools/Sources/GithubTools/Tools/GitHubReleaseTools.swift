import FeatureKit
import Foundation
import ToolCore

struct GitHubReleaseListTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.releaseList",
        "Lists the releases of a repository, newest first (release id, tag, flags, name, publication date).",
        params: [.limit, .page],
        title: "GitHub releases", action: "List", kind: .search, target: ["repo"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let response = try await runtime.client.send(
            GitHubRequest("GET", "\(repository.apiPath)/releases", query: args.pageQuery)
        )
        let releases = response.json?.arrayValue ?? []
        guard !releases.isEmpty else { return "Releases in \(repository.slug): none." }
        return "Releases in \(repository.slug) (\(releases.count), page \(args.page)):\n"
            + releases.map(GitHubRenderer.releaseLine).joined(separator: "\n")
            + GitHubRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

/// Resolves the release addressed by `releaseId`, `tag`, or neither (latest).
func releasePath(_ args: FeatureArguments, repository: GitHubRepository, allowLatest: Bool) throws -> String {
    if let id = args.int("releaseId") {
        guard id > 0 else { throw GitHubToolsError.invalidArgument("releaseId must be a positive integer.") }
        return "\(repository.apiPath)/releases/\(id)"
    }
    if let tag = args.string("tag") {
        return "\(repository.apiPath)/releases/tags/\(FeatureText.pathSegment(tag))"
    }
    guard allowLatest else { throw FeatureArgumentError.missing("releaseId or tag") }
    return "\(repository.apiPath)/releases/latest"
}

struct GitHubReleaseGetTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.releaseGet",
        "Shows one release with its notes and assets: by tag, by releaseId, or the latest published release when both are omitted.",
        params: [
            FeatureToolParameter("tag", .string, "Tag name of the release."),
            FeatureToolParameter("releaseId", .integer, "Release id (needed for drafts, which have no public tag lookup)."),
            FeatureToolParameter("maxBodyBytes", .integer, "Byte limit for the notes, 0-40000 (default 6000).")
        ],
        title: "GitHub release", action: "Read", target: ["tag", "releaseId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let release = try await runtime.client.json(
            GitHubRequest("GET", try releasePath(args, repository: repository, allowLatest: true))
        )
        return GitHubRenderer.releaseDetail(
            release, bodyBytes: FeatureText.clamp(args.int("maxBodyBytes"), default: 6_000, in: 0...40_000)
        )
    }
}

private let makeLatestValues = ["true", "false", "legacy"]

struct GitHubReleaseCreateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.releaseCreate",
        "Creates a release for a tag; the tag is created from target when it does not exist yet.",
        params: [
            FeatureToolParameter("tag", .string, "Tag name."),
            FeatureToolParameter("name", .string, "Release title."),
            FeatureToolParameter("body", .string, "Release notes in Markdown."),
            FeatureToolParameter("target", .string, "Branch or commit SHA for a new tag. Defaults to the default branch."),
            FeatureToolParameter("draft", .boolean, "Create as a draft."),
            FeatureToolParameter("prerelease", .boolean, "Mark as a prerelease."),
            FeatureToolParameter("generateNotes", .boolean, "Let GitHub generate the release notes."),
            FeatureToolParameter("makeLatest", .string, "true, false, or legacy.", allowed: makeLatestValues)
        ],
        required: ["tag"],
        mutating: true,
        title: "GitHub release", action: "Create", target: ["tag"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let release = try await runtime.client.json(GitHubRequest(
            "POST", "\(repository.apiPath)/releases",
            body: JSONValue.compactObject([
                ("tag_name", .string(try args.requireString("tag"))), ("name", args.string("name").json),
                ("body", args.text("body").json), ("target_commitish", args.string("target").json),
                ("draft", args.bool("draft").json), ("prerelease", args.bool("prerelease").json),
                ("generate_release_notes", args.bool("generateNotes").json),
                ("make_latest", try args.choice("makeLatest", makeLatestValues).json)
            ])
        ))
        return "Created \(GitHubRenderer.releaseLine(release)) in \(repository.slug): \(release.str("html_url") ?? "")"
    }
}

struct GitHubReleaseUpdateTool: GitHubTool {
    static let spec = FeatureToolSpec(
        "github.releaseUpdate",
        "Edits a release addressed by releaseId or tag: name, notes, draft or prerelease flags, tag, target, or latest marker.",
        params: [
            FeatureToolParameter("releaseId", .integer, "Release id."),
            FeatureToolParameter("tag", .string, "Tag of the release to edit, when releaseId is omitted."),
            FeatureToolParameter("name", .string, "New title."),
            FeatureToolParameter("body", .string, "New release notes."),
            FeatureToolParameter("draft", .boolean, "false publishes a draft."),
            FeatureToolParameter("prerelease", .boolean, "Prerelease flag."),
            FeatureToolParameter("newTag", .string, "Move the release to this tag name."),
            FeatureToolParameter("target", .string, "Branch or commit SHA used when the tag does not exist."),
            FeatureToolParameter("makeLatest", .string, "true, false, or legacy.", allowed: makeLatestValues)
        ],
        mutating: true,
        title: "GitHub release", action: "Update", target: ["releaseId", "tag"]
    )

    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String {
        let repository = try runtime.repo(args)
        let changes = JSONValue.compactObject([
            ("name", args.string("name").json), ("body", args.text("body").json),
            ("draft", args.bool("draft").json), ("prerelease", args.bool("prerelease").json),
            ("tag_name", args.string("newTag").json), ("target_commitish", args.string("target").json),
            ("make_latest", try args.choice("makeLatest", makeLatestValues).json)
        ])
        guard !(changes.objectValue ?? [:]).isEmpty else {
            throw GitHubToolsError.invalidArgument("pass at least one field to change.")
        }
        var path = try releasePath(args, repository: repository, allowLatest: false)
        if args.int("releaseId") == nil {
            let existing = try await runtime.client.json(GitHubRequest("GET", path))
            guard let id = existing.int("id") else {
                throw GitHubToolsError.invalidConfiguration("GitHub did not return the release id for this tag.")
            }
            path = "\(repository.apiPath)/releases/\(id)"
        }
        let release = try await runtime.client.json(GitHubRequest("PATCH", path, body: changes))
        return "Updated \(GitHubRenderer.releaseLine(release)) in \(repository.slug): \(release.str("html_url") ?? "")"
    }
}
