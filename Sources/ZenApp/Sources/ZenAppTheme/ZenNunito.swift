//
//  ZenNunito.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  Nunito, the font of the app: the faces the resource bundle of this target
//  ships and their registration with CoreText.
//

import CoreText
import Foundation
import SwiftUI

/// The Nunito faces the app ships (`Resources/Fonts`, SIL Open Font License
/// 1.1, `OFL.txt`), by their PostScript name, which is also their file name.
///
/// SwiftUI takes the weight and the italic of a view from these faces. There is
/// no Medium one: `.medium` is drawn in SemiBold.
enum ZenNunito: String, CaseIterable {
    case regular = "Nunito-Regular"
    case italic = "Nunito-Italic"
    case semibold = "Nunito-SemiBold"
    case semiboldItalic = "Nunito-SemiBoldItalic"
    case bold = "Nunito-Bold"
    case boldItalic = "Nunito-BoldItalic"

    /// The name of the resource bundle SwiftPM builds for this target
    /// (`<package>_<target>`), without the `.bundle` extension.
    static let resourceBundleName = "ZenApp_ZenAppTheme"

    /// Whether every face can be used. The first read registers them for this
    /// process, once: a `static let` is initialized lazily and thread-safely.
    static let isAvailable: Bool = register()

    /// The weight of the face, which the system font takes without Nunito.
    var weight: Font.Weight {
        switch self {
        case .regular, .italic: .regular
        case .semibold, .semiboldItalic: .semibold
        case .bold, .boldItalic: .bold
        }
    }

    /// Finds the resource bundle of this target without `Bundle.module`, which
    /// calls `fatalError` when the bundle is missing.
    private final class BundleFinder {}

    /// The files of the faces in the first resource bundle that has them all:
    /// in the app bundle, next to the executable, or with the code (Xcode
    /// previews).
    private static func faceURLs() -> [URL]? {
        let directories = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle(for: BundleFinder.self).resourceURL
        ]
        for directory in directories {
            guard
                let bundleURL = directory?.appendingPathComponent(resourceBundleName + ".bundle", isDirectory: true),
                let bundle = Bundle(url: bundleURL)
            else {
                continue
            }
            let urls = allCases.compactMap {
                bundle.url(forResource: $0.rawValue, withExtension: "ttf", subdirectory: "Fonts")
            }
            if urls.count == allCases.count {
                return urls
            }
        }
        return nil
    }

    /// Registers the faces and says whether each one then resolves by its name.
    /// When one does not, ``ZenFonts`` uses the system font.
    private static func register() -> Bool {
        guard let urls = faceURLs() else {
            return false
        }
        for url in urls {
            // It fails for a face that is registered already (an installed
            // Nunito), so the result is checked below.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return allCases.allSatisfy { face in
            let font = CTFontCreateWithName(face.rawValue as CFString, 12, nil)
            return CTFontCopyPostScriptName(font) as String == face.rawValue
        }
    }
}
