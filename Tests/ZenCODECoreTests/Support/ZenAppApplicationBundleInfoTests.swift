//
//  ZenAppApplicationBundleInfoTests.swift
//  ZenCODE
//
//  The `Info.plist` of `ZenCODE.app` describes every privacy access that the
//  app, or a feature process it starts, asks macOS for: without the usage
//  description, `tccd` refuses the access without asking.
//

#if os(macOS)
import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct ZenAppApplicationBundleInfoTests {
    /// The usage descriptions of voice mode and of the `macos.*` tools.
    private static let usageDescriptionKeys = [
        "NSMicrophoneUsageDescription",
        "NSSpeechRecognitionUsageDescription",
        "NSCalendarsFullAccessUsageDescription",
        "NSCalendarsUsageDescription",
        "NSRemindersFullAccessUsageDescription",
        "NSRemindersUsageDescription",
        "NSContactsUsageDescription",
        "NSAppleEventsUsageDescription"
    ]

    @Test(arguments: [true, false])
    func describesEveryPrivacyAccessTheAppAsksFor(hasIcon: Bool) throws {
        let info = ZenAppInstallation.applicationBundleInfo(version: "1.2.3", hasIcon: hasIcon)
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let written = try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        for key in Self.usageDescriptionKeys {
            let description = try #require(written[key] as? String, "missing \(key)")
            #expect(!description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "empty \(key)")
        }
        #expect(written["CFBundleIdentifier"] as? String == ZenAppInstallation.applicationBundleIdentifier)
        #expect(written["CFBundleVersion"] as? String == "1.2.3")
        #expect((written["CFBundleIconFile"] as? String == ZenAppInstallation.applicationIconName) == hasIcon)
    }
}
#endif
