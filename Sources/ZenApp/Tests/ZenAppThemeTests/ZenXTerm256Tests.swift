import AppKit
import SwiftUI
import Testing

@testable import ZenAppTheme

@Suite("ZenXTerm256")
struct ZenXTerm256Tests {
    private func bytes(_ index: Int) -> [Int] {
        let value = ZenXTerm256.rgb(index)
        return [value.red, value.green, value.blue].map { Int(($0 * 255).rounded()) }
    }

    @Test("system colors 0, 8 and 15")
    func systemColors() {
        #expect(bytes(0) == [0x00, 0x00, 0x00])
        #expect(bytes(8) == [0x7F, 0x7F, 0x7F])
        #expect(bytes(15) == [0xFF, 0xFF, 0xFF])
    }


    @Test("color cube indices 16, 81, 208 and 231")
    func colorCube() {
        #expect(bytes(16) == [0, 0, 0])
        #expect(bytes(81) == [0x5F, 0xD7, 0xFF])
        #expect(bytes(208) == [0xFF, 0x87, 0x00])
        #expect(bytes(231) == [255, 255, 255])
    }




}

@Suite("ZenPalette")
struct ZenPaletteTests {



    @Test("light text and status colors have readable contrast on their surfaces")
    func lightContrast() throws {
        let light = ZenPalette.light
        let onSurface = [
            light.textPrimary, light.textSecondary, light.textMuted, light.textSubtle,
            light.systemMessage, light.operationalMessage, light.failureMessage,
            light.accent, light.accentCount, light.statusQueued, light.statusActive,
            light.statusSuccess, light.statusFailure, light.statusInactive,
            light.fileSummaryHeader, light.fileCount, light.fileMetadata,
            light.fileHunk, light.filePath, light.fileHint, light.toolTitle,
            light.toolLabel, light.toolValue, light.toolParameter, light.toolDuration,
            light.chatTitle, light.chatBody, light.permissionTitle,
            light.permissionMarker, light.permissionChoice, light.permissionMetadata,
            light.thinking, light.suggestion, light.markdownDim, light.markdownBullet,
            light.markdownLink, light.markdownTableHeader,
        ] + light.headings
        for foreground in onSurface {
            #expect(try Self.contrastRatio(foreground, light.surface) >= 4.5)
        }
        let onCode = [
            light.codeForeground, light.codeGutter, light.inlineCodeForeground,
            light.syntaxKeyword, light.syntaxType, light.syntaxString,
            light.syntaxComment, light.syntaxNumber, light.syntaxAttribute,
            light.syntaxFunction, light.syntaxProperty, light.diffHunk, light.diffHeader,
        ]
        for foreground in onCode {
            #expect(try Self.contrastRatio(foreground, light.codeBackground) >= 4.5)
        }
        #expect(try Self.contrastRatio(light.codeHeaderForeground, light.codeHeaderBackground) >= 4.5)
        #expect(try Self.contrastRatio(light.diffAddition, light.diffAdditionBackground) >= 4.5)
        #expect(try Self.contrastRatio(light.diffRemoval, light.diffRemovalBackground) >= 4.5)
    }

    private static func contrastRatio(_ foreground: Color, _ background: Color) throws -> Double {
        let foreground = try #require(NSColor(foreground).usingColorSpace(.sRGB))
        let background = try #require(NSColor(background).usingColorSpace(.sRGB))
        let first = luminance(foreground)
        let second = luminance(background)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func luminance(_ color: NSColor) -> Double {
        func linear(_ component: Double) -> Double {
            component <= 0.04045
                ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent)
            + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    @Test("the color scheme selects the palette")
    func colorSchemeSelection() {
        #expect(ZenPalette.forColorScheme(.dark) == ZenPalette.dark)
        #expect(ZenPalette.forColorScheme(.light) == ZenPalette.light)
    }

}
