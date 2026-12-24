//
//  ZenCronMailServiceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import Testing
@testable import ZenCODERuntime
import ZenPackageMetadata

/// The mail of a scheduled run, sent through the `mail.send` service of a
/// feature.
@Suite
struct ZenCronMailServiceTests {
    private typealias Service = SwiftFeatureHostDeclaration.Service

    @Test
    func theCatalogServiceReceivesTheMessageAndItsFixedArguments() throws {
        let provider = try #require(
            SwiftBundledFeatureCatalog.catalogServiceProviders(ofKind: ZenCronMailDelivery.mailServiceKind).first
        )
        let arguments = ZenCronMailDelivery.sendArguments(
            service: provider.service,
            recipient: "user@example.com",
            subject: "Subject",
            body: "Body",
            attachments: [URL(fileURLWithPath: "/tmp/report.md")]
        )

        #expect(provider.service.tool == "macos.mail")
        #expect(arguments == [
            "action": .string("send"),
            "confirm": .bool(true),
            "to": .array([.string("user@example.com")]),
            "subject": .string("Subject"),
            "body": .string("Body"),
            "attachments": .array([.string("/tmp/report.md")])
        ])
    }

    @Test
    func theMessageWinsOverTheFixedArguments() {
        let service = Service(
            kind: ZenCronMailDelivery.mailServiceKind,
            tool: "sample.deliver",
            arguments: ["subject": .string("fixed"), "mode": .string("now")]
        )
        let arguments = ZenCronMailDelivery.sendArguments(
            service: service,
            recipient: "user@example.com",
            subject: "Subject",
            body: "Body"
        )

        #expect(arguments["subject"] == .string("Subject"))
        #expect(arguments["mode"] == .string("now"))
        #expect(arguments["attachments"] == nil)
    }

    /// The mail service of a fixture feature, which logs the calls it gets.
    private static func fixtureService(_ mode: String) -> Service {
        Service(
            kind: ZenCronMailDelivery.mailServiceKind,
            tool: "fixture.deliver",
            arguments: ["mode": .string(mode)]
        )
    }

    /// A bundle of the fixture feature and the log of its requests, beside
    /// the link that ran it.
    private static func fixtureBundle(
        id: String,
        in root: URL,
        manifestHost: SwiftFeatureHostDeclaration? = nil
    ) throws -> (bundle: SwiftFeatureBundle, log: URL) {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/contract-feature.sh")
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("feature")
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: script)
        let bundle = SwiftFeatureBundle(
            id: id,
            executableURL: executable,
            tools: [],
            toolNamePrefixes: ["fixture."],
            manifestHost: manifestHost
        )
        return (bundle, directory.appendingPathComponent("requests.log"))
    }

    private static func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cron-mail-\(UUID().uuidString)", isDirectory: true)
    }

    @Test
    func theFirstProviderByIDSendsAndNoOtherFeatureRuns() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let second = try Self.fixtureBundle(id: "b-sample", in: root)
        let first = try Self.fixtureBundle(id: "a-sample", in: root)
        let other = try Self.fixtureBundle(id: "0-sample", in: root)
        // As the catalog would declare them: a manifest declares no service.
        let declarations = [
            "b-sample": SwiftFeatureHostDeclaration(services: [Self.fixtureService("second")]),
            "a-sample": SwiftFeatureHostDeclaration(services: [Self.fixtureService("first")])
        ]

        try await ZenCronFeatureMailSender(
            workingDirectory: root,
            bundles: [second.bundle, other.bundle, first.bundle],
            declaration: { declarations[$0.id] }
        ).send(to: "user@example.com", subject: "Subject", body: "Body", attachments: [])

        let requests = try String(contentsOf: first.log, encoding: .utf8)
        #expect(requests.hasPrefix("invoke|fixture.deliver|"))
        #expect(requests.contains(#""mode":"first""#))
        #expect(requests.contains(#""subject":"Subject""#))
        #expect(!FileManager.default.fileExists(atPath: second.log.path))
        #expect(!FileManager.default.fileExists(atPath: other.log.path))
    }

    /// Only the catalog declares services: one of an installed manifest is
    /// never called, and the fallback line says that nothing can send.
    @Test
    func aServiceOfAManifestIsNeverCalled() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let feature = try Self.fixtureBundle(
            id: "sample-tools",
            in: root,
            manifestHost: SwiftFeatureHostDeclaration(services: [Self.fixtureService("manifest")])
        )
        var standardError = Data()

        let delivered = await ZenCronMailDelivery.deliver(
            [],
            format: .text,
            to: "user@example.com",
            subject: "Subject",
            attachmentName: "report.md",
            attachmentsDirectory: root.appendingPathComponent("attachments", isDirectory: true),
            sender: ZenCronFeatureMailSender(workingDirectory: root, bundles: [feature.bundle]),
            writeStandardOutput: { _ in },
            writeStandardError: { standardError.append($0) }
        )

        #expect(!delivered)
        #expect(!FileManager.default.fileExists(atPath: feature.log.path))
        #expect(
            String(decoding: standardError, as: UTF8.self)
                == "ZenCODE: mail delivery to user@example.com failed: "
                + "no installed and enabled feature can send mail "
                + "(install or enable the macOS feature with `zen --setup`)\n"
        )
    }

    /// Delivery depends on the catalog having a mail service for the
    /// platform: the only one belongs to a feature not installed on Linux.
    @Test
    func deliveryIsActivatedByAMailServiceOfThePlatform() {
        let environment = [ZenCronMailDelivery.mailToEnvironmentKey: "user@example.com"]
        func recipient(available: Bool) -> String? {
            ZenCronMailDelivery.recipient(
                environment: environment,
                standardOutputIsTerminal: false,
                mailServiceAvailable: available
            )
        }

        #expect(recipient(available: true) == "user@example.com")
        #expect(recipient(available: false) == nil)
        #expect(!ZenCronMailDelivery.mailServiceIsAvailable { $0?.isInstalledOnLinux == true })
        #expect(ZenCronMailDelivery.mailServiceIsAvailable { _ in true })
        #if os(macOS)
        #expect(ZenCronMailDelivery.recipient(environment: environment, standardOutputIsTerminal: false)
            == "user@example.com")
        #else
        #expect(ZenCronMailDelivery.recipient(environment: environment, standardOutputIsTerminal: false) == nil)
        #endif
    }

    @Test
    func withoutAProviderTheErrorSaysWhatToInstall() async throws {
        let sender = ZenCronFeatureMailSender(
            workingDirectory: FileManager.default.temporaryDirectory,
            bundles: []
        )

        await #expect(throws: ZenCronMailDeliveryError.mailServiceUnavailable) {
            try await sender.send(to: "user@example.com", subject: "S", body: "B", attachments: [])
        }
        #expect(
            ZenCronMailDeliveryError.mailServiceUnavailable.errorDescription
                == "no installed and enabled feature can send mail "
                + "(install or enable the macOS feature with `zen --setup`)"
        )
    }
}
