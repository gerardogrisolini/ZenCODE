import Foundation
import ToolCore

enum GitLabRelease {
    static let tag = GLParam("tag", .string, "Tag name of the release.")

    static func path(_ project: GitLabProjectRef, _ tag: String) -> String {
        "\(project.apiPath)/releases/\(GitLabText.pathSegment(tag))"
    }

    /// `[{"name": "...", "url": "https://...", "linkType": "package"}]`
    static func links(_ value: JSONValue?) throws -> JSONValue? {
        guard let value else { return nil }
        guard let array = value.arrayValue else {
            throw GitLabToolsError.invalidArgument("links must be an array of {name, url}.")
        }
        let links = try array.map { item -> JSONValue in
            guard let name = item.str("name")?.nilIfBlank, let url = item.str("url")?.nilIfBlank else {
                throw GitLabToolsError.invalidArgument("each link needs name and url.")
            }
            return glObject([
                ("name", .string(name)),
                ("url", .string(url)),
                ("link_type", (item.str("linkType") ?? item.str("link_type")).json)
            ])
        }
        return glObject([("links", .array(links))])
    }
}

struct GitLabReleaseListTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.releaseList",
        "Lists the releases of a GitLab project, newest first.",
        params: [.limit, .page],
        title: "GitLab releases", action: "List", kind: .search, target: ["project"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let response = try await runtime.client().send(
            GitLabRequest("GET", "\(project.apiPath)/releases", query: args.pageQuery)
        )
        let items = response.json?.arrayValue ?? []
        guard !items.isEmpty else { return "No releases in \(project.display) on page \(args.page)." }
        return "Releases in \(project.display) (page \(args.page)):\n"
            + items.map(GitLabRenderer.releaseLine).joined(separator: "\n")
            + GitLabRenderer.moreNote(response.hasNextPage, page: args.page)
    }
}

struct GitLabReleaseGetTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.releaseGet",
        "Shows one release by tag: notes, commit, milestones, and asset links.",
        params: [
            GitLabRelease.tag,
            GLParam("maxBytes", .integer, "Byte limit for the notes, 500-60000 (default 6000).")
        ],
        required: ["tag"],
        outputCeiling: 80_000,
        title: "GitLab release", action: "Read", target: ["tag"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let tag = try args.requireString("tag")
        let release = try await runtime.client().json(GitLabRequest("GET", GitLabRelease.path(project, tag)))
        return GitLabRenderer.releaseDetail(
            release, bodyBytes: GitLabText.clamp(args.int("maxBytes"), default: 6_000, in: 500...60_000)
        )
    }
}

struct GitLabReleaseCreateTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.releaseCreate",
        "Creates a release for a tag. When the tag does not exist yet, pass ref and GitLab creates the tag there.",
        params: [
            GitLabRelease.tag,
            GLParam("name", .string, "Release title (defaults to the tag)."),
            GLParam("description", .string, "Release notes (Markdown)."),
            GLParam("ref", .string, "Branch or commit SHA to create the tag from, when the tag does not exist."),
            GLParam("milestones", .stringArray, "Milestone titles to associate."),
            GLParam("releasedAt", .string, "Release date as ISO 8601, for an upcoming or historical release."),
            GLParam("links", .objectArray, "Asset links: [{name, url, linkType}] (linkType: other, runbook, image, package).")
        ],
        required: ["tag"],
        mutating: true,
        title: "GitLab release", action: "Create", target: ["tag"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let tag = try args.requireString("tag")
        let release = try await runtime.client().json(GitLabRequest("POST", "\(project.apiPath)/releases", body: glObject([
            ("tag_name", .string(tag)),
            ("name", args.string("name").json),
            ("description", args.text("description").json),
            ("ref", args.string("ref").json),
            ("milestones", args.strings("milestones").json),
            ("released_at", args.string("releasedAt").json),
            ("assets", try GitLabRelease.links(args.value("links")))
        ])))
        return "Created in \(project.display):\n" + GitLabRenderer.releaseDetail(release)
    }
}

struct GitLabReleaseUpdateTool: GitLabTool {
    static let spec = GLToolSpec(
        "gitlab.releaseUpdate",
        "Edits a release: title, notes, milestones, or release date.",
        params: [
            GitLabRelease.tag,
            GLParam("name", .string, "New release title."),
            GLParam("description", .string, "New release notes (Markdown)."),
            GLParam("milestones", .stringArray, "Replace the associated milestone titles (an empty array removes them)."),
            GLParam("releasedAt", .string, "Release date as ISO 8601.")
        ],
        required: ["tag"],
        mutating: true,
        title: "GitLab release", action: "Update", target: ["tag"]
    )

    func perform(_ args: GLArgs, _ runtime: GLRuntime) async throws -> String {
        let project = try runtime.gitlabProject(args)
        let tag = try args.requireString("tag")
        let body = glObject([
            ("name", args.string("name").json),
            ("description", args.text("description").json),
            ("milestones", args.strings("milestones").json),
            ("released_at", args.string("releasedAt").json)
        ])
        guard body.objectValue?.isEmpty == false else {
            throw GitLabToolsError.invalidArgument("pass at least one field to change.")
        }
        let release = try await runtime.client().json(GitLabRequest("PUT", GitLabRelease.path(project, tag), body: body))
        return "Updated in \(project.display):\n" + GitLabRenderer.releaseDetail(release)
    }
}
