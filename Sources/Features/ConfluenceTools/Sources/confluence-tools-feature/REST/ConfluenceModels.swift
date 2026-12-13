import Foundation
import ToolCore

struct ConfluenceSpace: Sendable, Equatable {
    let id: String
    let key: String?
    let name: String?
    let type: String?
    let status: String?
    let webPath: String?
}

struct ConfluenceVersion: Sendable, Equatable {
    let number: Int?
    let createdAt: String?
    let authorId: String?
    let message: String?
    let minorEdit: Bool?
}

struct ConfluenceSearchResult: Sendable, Equatable {
    let id: String?
    let type: String?
    let title: String
    let spaceKey: String?
    let spaceName: String?
    let versionNumber: Int?
    let lastModified: String?
    let excerpt: String?
    let webPath: String?
}

struct ConfluenceSearchPage: Sendable {
    let page: ConfluenceListPage<ConfluenceSearchResult>
    let totalSize: Int?
    let cql: String
}

/// How the `atlas_doc_format` body of a page or comment was found.
enum ConfluenceBody: Sendable, Equatable {
    case document(JSONValue)
    case missing
    case malformed
}

struct ConfluencePageDocument: Sendable {
    let id: String
    let title: String?
    let status: String?
    let spaceId: String?
    let parentId: String?
    let parentType: String?
    let createdAt: String?
    let authorId: String?
    let version: ConfluenceVersion?
    let webPath: String?
    let body: ConfluenceBody
    /// Resolved best-effort with a second request.
    var space: ConfluenceSpace?
}

struct ConfluenceChild: Sendable, Equatable {
    let id: String
    let type: String?
    let title: String?
    let status: String?
    let spaceId: String?
}

struct ConfluenceAncestor: Sendable, Equatable {
    let id: String
    let type: String
    var title: String?
}

struct ConfluenceAncestorPage: Sendable {
    /// Highest ancestor first, as Confluence returns them.
    let ancestors: [ConfluenceAncestor]
    /// Set when the window was full, so more ancestors may exist above the
    /// first one: `<type>:<id>` of that first ancestor.
    let nextCursor: String?
}

enum ConfluenceCommentKind: String, Sendable, Equatable, CaseIterable {
    case footer
    case inline

    var pathComponent: String { "\(rawValue)-comments" }
}

struct ConfluenceComment: Sendable {
    let id: String
    let kind: ConfluenceCommentKind
    let status: String?
    let version: ConfluenceVersion?
    let body: ConfluenceBody
    let webPath: String?
    let resolutionStatus: String?
    let originalSelection: String?
    let markerReference: String?
}

struct ConfluenceAttachment: Sendable, Equatable {
    let id: String
    let title: String?
    let status: String?
    let mediaType: String?
    let mediaTypeDescription: String?
    let fileSize: Int64?
    /// Identifier the page body uses for this file in its media nodes.
    let fileId: String?
    let comment: String?
    let createdAt: String?
    let version: ConfluenceVersion?
    let webPath: String?
    let downloadPath: String?
}

/// Maps Confluence JSON payloads to the models above. Unknown or missing
/// fields become `nil`; an entry without an identifier is dropped.
enum ConfluenceParser {
    static func results(in body: JSONValue) -> [JSONValue] {
        body["results"]?.arrayValue ?? []
    }

    static func version(_ value: JSONValue?) -> ConfluenceVersion? {
        guard let value, value.objectValue != nil else { return nil }
        return ConfluenceVersion(
            number: value["number"]?.intValue,
            createdAt: value["createdAt"]?.text ?? value["when"]?.text,
            authorId: value["authorId"]?.text ?? value["by"]?["accountId"]?.text,
            message: value["message"]?.text,
            minorEdit: value["minorEdit"]?.boolValue
        )
    }

    static func space(_ value: JSONValue) -> ConfluenceSpace? {
        guard let id = value["id"]?.identifierText else { return nil }
        return ConfluenceSpace(
            id: id,
            key: value["key"]?.text,
            name: value["name"]?.text,
            type: value["type"]?.text,
            status: value["status"]?.text,
            webPath: value["_links"]?["webui"]?.text
        )
    }

    static func body(_ value: JSONValue?) -> ConfluenceBody {
        guard let representation = value?["atlas_doc_format"] else { return .missing }
        if let document = representation["value"], document.objectValue != nil {
            return .document(document)
        }
        guard let raw = representation["value"]?.stringValue else { return .missing }
        guard let trimmed = raw.nilIfBlank else { return .missing }
        guard let document = ConfluenceJSON.decode(Data(trimmed.utf8)), document.objectValue != nil else {
            return .malformed
        }
        return .document(document)
    }

    static func page(_ value: JSONValue) -> ConfluencePageDocument? {
        guard let id = value["id"]?.identifierText else { return nil }
        return ConfluencePageDocument(
            id: id,
            title: value["title"]?.text,
            status: value["status"]?.text,
            spaceId: value["spaceId"]?.identifierText,
            parentId: value["parentId"]?.identifierText,
            parentType: value["parentType"]?.text,
            createdAt: value["createdAt"]?.text,
            authorId: value["authorId"]?.text,
            version: version(value["version"]),
            webPath: value["_links"]?["webui"]?.text,
            body: body(value["body"]),
            space: nil
        )
    }

    static func searchResult(_ value: JSONValue) -> ConfluenceSearchResult? {
        let content = value["content"]
        let space = content?["space"] ?? value["space"]
        guard let title = content?["title"]?.text ?? value["title"]?.text else { return nil }
        return ConfluenceSearchResult(
            id: content?["id"]?.identifierText,
            type: content?["type"]?.text ?? value["entityType"]?.text,
            title: title,
            spaceKey: space?["key"]?.text,
            spaceName: space?["name"]?.text ?? value["resultGlobalContainer"]?["title"]?.text,
            versionNumber: content?["version"]?["number"]?.intValue,
            lastModified: value["lastModified"]?.text ?? content?["version"]?["when"]?.text,
            excerpt: value["excerpt"]?.text,
            webPath: content?["_links"]?["webui"]?.text ?? value["url"]?.text
        )
    }

    static func child(_ value: JSONValue) -> ConfluenceChild? {
        guard let id = value["id"]?.identifierText else { return nil }
        return ConfluenceChild(
            id: id,
            type: value["type"]?.text,
            title: value["title"]?.text,
            status: value["status"]?.text,
            spaceId: value["spaceId"]?.identifierText
        )
    }

    static func ancestor(_ value: JSONValue) -> ConfluenceAncestor? {
        guard let id = value["id"]?.identifierText else { return nil }
        return ConfluenceAncestor(id: id, type: value["type"]?.text?.lowercased() ?? "unknown", title: value["title"]?.text)
    }

    static func comment(_ value: JSONValue, kind: ConfluenceCommentKind) -> ConfluenceComment? {
        guard let id = value["id"]?.identifierText else { return nil }
        let properties = value["properties"]
        return ConfluenceComment(
            id: id,
            kind: kind,
            status: value["status"]?.text,
            version: version(value["version"]),
            body: body(value["body"]),
            webPath: value["_links"]?["webui"]?.text,
            resolutionStatus: value["resolutionStatus"]?.text,
            originalSelection: properties?["inlineOriginalSelection"]?.text
                ?? properties?["inline-original-selection"]?.text,
            markerReference: properties?["inlineMarkerRef"]?.text ?? properties?["inline-marker-ref"]?.text
        )
    }

    static func attachment(_ value: JSONValue) -> ConfluenceAttachment? {
        guard let id = value["id"]?.identifierText else { return nil }
        let size: Int64?
        if let number = value["fileSize"]?.numberValue, number >= 0, number < 9e15 {
            size = Int64(number)
        } else {
            size = value["fileSize"]?.stringValue.flatMap { Int64($0) }
        }
        return ConfluenceAttachment(
            id: id,
            title: value["title"]?.text,
            status: value["status"]?.text,
            mediaType: value["mediaType"]?.text,
            mediaTypeDescription: value["mediaTypeDescription"]?.text,
            fileSize: size,
            fileId: value["fileId"]?.text,
            comment: value["comment"]?.text,
            createdAt: value["createdAt"]?.text,
            version: version(value["version"]),
            webPath: value["webuiLink"]?.text ?? value["_links"]?["webui"]?.text,
            downloadPath: value["downloadLink"]?.text ?? value["_links"]?["download"]?.text
        )
    }
}
