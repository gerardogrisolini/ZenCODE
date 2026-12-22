//
//  FigmaStorage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Locations owned by the Figma feature inside the ZenCODE support
//  directory (`~/.zencode`, or the directory ZenCODE itself was started
//  with): the login credential store and rendered image artifacts.
//

import FeatureKit
import Foundation

enum FigmaStorage {
    static func featureDirectoryURL(environment: [String: String]) -> URL {
        FeatureSupportDirectory.url(environment: environment).appendingPathComponent("figma", isDirectory: true)
    }

    /// `<support>/figma/credentials/login.json`, written by the login flow only.
    static func credentialFileURL(environment: [String: String]) -> URL {
        featureDirectoryURL(environment: environment)
            .appendingPathComponent("credentials", isDirectory: true)
            .appendingPathComponent("login.json", isDirectory: false)
    }

    /// Private directory for rendered images handed to the host as attachments.
    static func artifactDirectoryURL(environment: [String: String]) throws -> URL {
        let directory = featureDirectoryURL(environment: environment)
            .appendingPathComponent("artifacts", isDirectory: true)
        try FeaturePrivateFile.createDirectory(directory)
        return directory.standardizedFileURL
    }
}
