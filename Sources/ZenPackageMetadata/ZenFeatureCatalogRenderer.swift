//
//  ZenFeatureCatalogRenderer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation

/// One feature of the generated catalog, read from the package's
/// `feature-distribution.json` or from an entry of `feature-catalog.json`.
public struct ZenFeatureCatalogRecord {
    public let id: String
    public let productName: String
    public let sourceRelativePath: String
    public let isInstalledOnLinux: Bool
    /// The catalog keys of the declaration, as written there. The `host` block
    /// is copied whole: its schema belongs to the runtime that reads it.
    fileprivate let object: [String: Any]

    /// The `host` block, as written in the declaration.
    public var host: [String: Any]? { object["host"] as? [String: Any] }

    public init(json data: Data) throws {
        try self.init(object: JSONSerialization.jsonObject(with: data))
    }

    /// - Parameter object: the declaration as `JSONSerialization` returns it.
    ///   Keys that do not belong in the catalog are dropped.
    public init(object: Any) throws {
        guard let declaration = object as? [String: Any] else {
            throw ZenFeatureCatalogError("feature declaration is not a JSON object")
        }
        let shape: Shape
        do {
            shape = try JSONDecoder().decode(Shape.self, from: JSONSerialization.data(withJSONObject: declaration))
        } catch {
            let name = declaration["id"] as? String ?? "without id"
            throw ZenFeatureCatalogError("invalid feature declaration (\(name)): \(error)")
        }
        guard declaration["host"] == nil || declaration["host"] is [String: Any] else {
            throw ZenFeatureCatalogError("the host block of \(shape.id) is not a JSON object")
        }
        id = shape.id
        productName = shape.productName
        sourceRelativePath = shape.sourceRelativePath
        isInstalledOnLinux = shape.isInstalledOnLinux
        let catalogKeys = Set(Shape.CodingKeys.allCases.map(\.rawValue)).union(["host"])
        self.object = declaration.filter { catalogKeys.contains($0.key) }
    }

    /// The type of every catalog key but `host`.
    private struct Shape: Decodable {
        let id: String
        let productName: String
        let sourceRelativePath: String
        let isInstalledOnLinux: Bool
        let description: String?
        let toolNamePrefixes: [String]?
        let toolNameAliases: [String]?
        let discoversToolsAtRuntime: Bool?
        let supportsPersistentSession: Bool?
        let invocationTimeoutSeconds: Double?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case id
            case productName
            case sourceRelativePath
            case isInstalledOnLinux
            case description
            case toolNamePrefixes
            case toolNameAliases
            case discoversToolsAtRuntime
            case supportsPersistentSession
            case invocationTimeoutSeconds
        }
    }
}

public struct ZenFeatureCatalogError: LocalizedError {
    public let message: String

    init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Renders `feature-catalog.json` and `ZenBundledFeatureCatalog.swift`.
///
/// `Scripts/GenerateFeatureCatalog.swift` and `feature.promote` both render
/// through this type, so they write the same bytes for the same declarations.
/// `swiftc` compiles this file together with the script: it can use only
/// Foundation and no `package` symbol.
public enum ZenFeatureCatalogRenderer {
    public static let schemaVersion = 1

    /// The two generated files. The order of `records` does not matter.
    public static func render(
        _ records: [ZenFeatureCatalogRecord]
    ) throws -> (declarativeCatalog: Data, swiftCatalog: Data) {
        try rejectDuplicates(records.map(\.id), name: "ids")
        try rejectDuplicates(records.map(\.productName), name: "products")
        let records = records.sorted { $0.id < $1.id }

        var declarativeCatalog = try JSONSerialization.data(
            withJSONObject: ["schemaVersion": schemaVersion, "features": records.map(\.object)] as [String: Any],
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        declarativeCatalog.append(0x0A)
        return (declarativeCatalog, Data(try swiftSource(records).utf8))
    }

    private static func rejectDuplicates(_ values: [String], name: String) throws {
        let duplicates = Dictionary(grouping: values, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        guard duplicates.isEmpty else {
            throw ZenFeatureCatalogError("duplicate feature \(name): \(duplicates.joined(separator: ", "))")
        }
    }

    private static func swiftSource(_ records: [ZenFeatureCatalogRecord]) throws -> String {
        let entries = try records.map { record in
            let declaration = try JSONSerialization.data(
                withJSONObject: record.object,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            return """
                    ZenBundledFeatureMetadata(
                        id: \(literal(record.id)),
                        productName: \(literal(record.productName)),
                        sourceRelativePath: \(literal(record.sourceRelativePath)),
                        isInstalledOnLinux: \(record.isInstalledOnLinux),
                        declarationJSON: \(literal(String(decoding: declaration, as: UTF8.self))),
                    )
            """
        }.joined(separator: ",\n")
        return """
        //
        //  ZenBundledFeatureCatalog.swift
        //  Generated by Scripts/GenerateFeatureCatalog.swift. Do not edit by hand.
        //

        public struct ZenBundledFeatureMetadata: Sendable, Equatable, Hashable {
            public let id: String
            public let productName: String
            public let sourceRelativePath: String
            public let isInstalledOnLinux: Bool
            /// The whole catalog record as compact JSON with sorted keys.
            public let declarationJSON: String

            public init(
                id: String,
                productName: String,
                sourceRelativePath: String,
                isInstalledOnLinux: Bool,
                declarationJSON: String
            ) {
                self.id = id
                self.productName = productName
                self.sourceRelativePath = sourceRelativePath
                self.isInstalledOnLinux = isInstalledOnLinux
                self.declarationJSON = declarationJSON
            }
        }

        public enum ZenBundledFeatureCatalog {
            public static let declarativeCatalogFilename = "feature-catalog.json"

            public static let all: [ZenBundledFeatureMetadata] = [
        \(entries)
            ]

            public static func feature(id: String) -> ZenBundledFeatureMetadata? {
                all.first { $0.id == id }
            }

            public static var linuxInstallerProductNames: [String] {
                all.filter(\\.isInstalledOnLinux).map(\\.productName)
            }
        }
        """ + "\n"
    }

    /// `value` as a single-line Swift string literal.
    static func literal(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                escaped += "\\u{\(String(scalar.value, radix: 16))}"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }
}
