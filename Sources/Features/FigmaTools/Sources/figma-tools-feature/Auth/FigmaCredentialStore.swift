//
//  FigmaCredentialStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  File-backed store of the Figma login. Only the login flow writes it:
//  `<support>/figma/credentials/login.json`, 0600 inside a 0700 directory,
//  written atomically. Nothing reads credentials from the environment.
//

import FeatureKit
import Foundation
import ToolCore

/// The signed-in Figma account and the access token verified at login.
struct FigmaStoredCredential: Codable, Equatable, Sendable {
    let accessToken: String
    let accountHandle: String?
    let accountEmail: String?
    let signedInAt: Date

    /// Human-readable account label; never contains the token.
    var accountLabel: String {
        var label = accountHandle?.nilIfBlank ?? "Figma user"
        if let email = accountEmail?.nilIfBlank {
            label += " <\(email)>"
        }
        return label
    }
}

struct FigmaCredentialStore: Sendable {
    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL.standardizedFileURL
    }

    init(environment: [String: String]) {
        self.init(fileURL: FigmaStorage.credentialFileURL(environment: environment))
    }

    /// Returns the stored login, `nil` when nobody is signed in. A store that
    /// is unreadable, corrupt, or accessible to other users is reported as
    /// `invalidCredentialStore`, which makes the caller sign in again.
    func load(fileManager: FileManager = .default) throws -> FigmaStoredCredential? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        if let permissions = (try? fileManager.attributesOfItem(atPath: fileURL.path))?[.posixPermissions] as? NSNumber,
           permissions.intValue & 0o077 != 0 {
            throw FigmaToolsError.invalidCredentialStore("the login file is accessible to other users")
        }
        guard let data = fileManager.contents(atPath: fileURL.path) else {
            throw FigmaToolsError.invalidCredentialStore("the login file cannot be read")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let credential = try? decoder.decode(FigmaStoredCredential.self, from: data),
              FigmaCredentialStore.isWellFormedToken(credential.accessToken) else {
            throw FigmaToolsError.invalidCredentialStore("the login file is corrupt")
        }
        return credential
    }

    func save(_ credential: FigmaStoredCredential, fileManager: FileManager = .default) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(credential)

        do {
            try FeaturePrivateFile.replace(fileURL, with: data, fileManager: fileManager)
        } catch let failure as FeaturePrivateFile.Failure {
            throw FigmaToolsError.invalidCredentialStore(
                "unable to \(failure.step.rawValue) the login file (errno \(failure.code))"
            )
        }
    }

    /// Deletes the stored login. Returns `false` when nobody was signed in.
    @discardableResult
    func remove(fileManager: FileManager = .default) throws -> Bool {
        do {
            return try FeaturePrivateFile.remove(fileURL, fileManager: fileManager)
        } catch {
            throw FigmaToolsError.invalidCredentialStore("unable to remove the login file")
        }
    }

    /// Printable ASCII without spaces, so the token cannot split HTTP headers.
    static func isWellFormedToken(_ token: String) -> Bool {
        !token.isEmpty
            && token.count <= 4_096
            && token.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
    }
}
