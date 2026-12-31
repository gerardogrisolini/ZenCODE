//
//  ZenCodeSigning.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Foundation

/// What the code signatures of `zen` and of `ZenCODE.app` contain on macOS:
/// the identifiers, the entitlements, and the descriptions of the permissions
/// they ask for.
///
/// `Scripts/install.sh` signs `zen`, and `zen --ui` signs the app, with the
/// same local identity: a self-signed certificate that the installer creates
/// once and keeps in the login keychain (`Scripts/signing-support.sh`). The
/// designated requirement of a program signed that way names its identifier and
/// the certificate, not the build, so the Keychain and the privacy permissions
/// (TCC) recognize the next version as the same program. TCC also records the
/// path of a bare executable, so `zen` keeps its permissions as long as it is
/// installed in the same place. Without the identity both are signed ad hoc, and
/// every build is a new program to macOS.
///
/// This file is also compiled alone, with `Scripts/GenerateZenSigningFiles.swift`,
/// to write the files the installer needs: import only Foundation, and use no
/// other declaration of the module.
enum ZenCodeSigning {
    /// The signing identifier of `zen`, and its `CFBundleIdentifier`.
    ///
    /// Do not change it: it is part of the requirement by which the Keychain and
    /// TCC recognize `zen`, and it names the `UserDefaults.standard` domain,
    /// which holds the folders the user trusts. A `zen` without an `Info.plist`
    /// takes that domain from its file name, which is the same.
    static let zenIdentifier = "zen"

    /// The entitlements of `zen` and of the app, both signed with the hardened
    /// runtime, which refuses all of this otherwise.
    ///
    /// The privacy ones let macOS ask the user, who still decides. They are
    /// needed by the process macOS holds responsible for the request: the app
    /// opened from the Finder and the `zen` that launchd starts answer for the
    /// feature processes and the `osascript` they run. Reminders and speech
    /// recognition need no entitlement.
    ///
    /// Never add `com.apple.security.cs.allow-dyld-environment-variables` or
    /// `com.apple.security.get-task-allow`: with either, any program could run
    /// its own code as `zen` and read what the Keychain gives only to `zen`.
    static let entitlements: [String: Bool] = [
        // Live voice.
        "com.apple.security.device.audio-input": true,
        // Calendar events.
        "com.apple.security.personal-information.calendars": true,
        // Contacts.
        "com.apple.security.personal-information.addressbook": true,
        // Mail and the other apps that features control through `osascript`.
        "com.apple.security.automation.apple-events": true,
        // The DS4 engine, `libzencode-ds4.dylib`, built on this Mac and loaded
        // with `dlopen`. Library validation accepts only libraries of Apple or
        // of the same Team ID, and a local certificate has no Team ID: it
        // refuses the engine even when it is signed with the same identity.
        //
        // macOS then loads any library, and the engine is a file the user can
        // write: `DS4EngineTrust` loads it only when it is signed with the
        // certificate of `zen`. Injection through `DYLD_INSERT_LIBRARIES`
        // stays blocked.
        "com.apple.security.cs.disable-library-validation": true
    ]

    /// The usage descriptions of what `ZenCODERuntime` itself asks for: live
    /// voice, which records the microphone, and the transcription of Telegram
    /// voice messages. Those of the features are in the feature catalog.
    static let hostUsageDescriptions = [
        "NSMicrophoneUsageDescription": "ZenCODE listens to the microphone in live voice.",
        "NSSpeechRecognitionUsageDescription": "ZenCODE turns Telegram voice messages into text."
    ]

    /// The `Info.plist` that the installer links into `zen` (section
    /// `__TEXT,__info_plist`), for the ZenCODE `version` and the usage
    /// descriptions the features declare. macOS reads it when `zen` is the
    /// process responsible for a permission request.
    static func zenInfo(version: String, featureUsageDescriptions: [String: String]) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "ZenCODE",
            "CFBundleIdentifier": zenIdentifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "ZenCODE",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": version
        ]
        addUsageDescriptions(featureUsageDescriptions, to: &info)
        return info
    }

    /// Adds to `info` ``hostUsageDescriptions`` and those the features declare.
    /// Of the latter, only `NS…UsageDescription` keys are taken, so a
    /// declaration cannot change anything else, and a key already there is kept.
    static func addUsageDescriptions(_ declared: [String: String], to info: inout [String: Any]) {
        info.merge(hostUsageDescriptions) { current, _ in current }
        for (key, description) in declared
        where key.hasPrefix("NS") && key.hasSuffix("UsageDescription") && info[key] == nil {
            info[key] = description
        }
    }

    /// The property list `codesign --entitlements` reads.
    static func entitlementsData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
    }
}
#endif
