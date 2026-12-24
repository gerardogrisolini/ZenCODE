//
//  ZenAppBundleInfoTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

#if os(macOS)
import Foundation
import Testing
@testable import ZenCODERuntime

/// The `Info.plist` of `ZenCODE.app`: the keys of the application and the
/// usage descriptions the features declare.
@Suite
struct ZenAppBundleInfoTests {
    @Test
    func theDictionaryKeepsItsKeysAndValues() {
        let expected: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "ZenCODE",
            "CFBundleExecutable": ZenAppInstallation.productName,
            "CFBundleIconFile": "ZenCODE",
            "CFBundleIdentifier": "com.zencode.app",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "ZenCODE",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "1.2.3",
            "LSApplicationCategoryType": "public.app-category.developer-tools",
            "LSMinimumSystemVersion": "26.0",
            "NSAppleEventsUsageDescription": "ZenCODE controls Mail, Messages, Notes, and Photos for the macos.* tools.",
            "NSCalendarsFullAccessUsageDescription": "ZenCODE reads and changes your events for the macos.calendar tool.",
            "NSCalendarsUsageDescription": "ZenCODE reads and changes your events for the macos.calendar tool.",
            "NSContactsUsageDescription": "ZenCODE reads and changes your contacts for the macos.contacts tool.",
            "NSHighResolutionCapable": true,
            "NSMicrophoneUsageDescription": "ZenCODE listens to the microphone in live voice.",
            "NSPrincipalClass": "NSApplication",
            "NSRemindersFullAccessUsageDescription": "ZenCODE reads and changes your reminders for the macos.reminders tool.",
            "NSRemindersUsageDescription": "ZenCODE reads and changes your reminders for the macos.reminders tool.",
            "NSSpeechRecognitionUsageDescription": "ZenCODE turns Telegram voice messages into text."
        ]

        let info = ZenAppInstallation.applicationBundleInfo(version: "1.2.3", hasIcon: true)

        #expect(info as NSDictionary == expected as NSDictionary)
    }

    @Test
    func aDeclarationAddsOnlyNewUsageDescriptions() {
        var info: [String: Any] = ["NSMicrophoneUsageDescription": "Application.", "CFBundleName": "ZenCODE"]

        ZenAppInstallation.addUsageDescriptions(
            [
                "NSCameraUsageDescription": "Feature.",
                "NSMicrophoneUsageDescription": "Feature.",
                "CFBundleName": "Feature.",
                "LSUIElement": "Feature."
            ],
            to: &info
        )

        #expect(info as NSDictionary == [
            "NSCameraUsageDescription": "Feature.",
            "NSMicrophoneUsageDescription": "Application.",
            "CFBundleName": "ZenCODE"
        ] as NSDictionary)
    }
}
#endif
