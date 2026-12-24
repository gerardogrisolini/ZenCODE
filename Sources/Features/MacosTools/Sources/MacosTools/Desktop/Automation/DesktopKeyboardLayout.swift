import Carbon
import CoreGraphics
import Foundation

/// Modifier layer used while searching which physical key produces a character.
enum DesktopKeyLayer: CaseIterable, Sendable {
    case none, shift, option, shiftOption

    /// Carbon modifier bits shifted right by 8, as expected by `UCKeyTranslate`.
    var ucModifierState: UInt32 {
        switch self {
        case .none: 0
        case .shift: 2
        case .option: 8
        case .shiftOption: 10
        }
    }

    var eventFlags: CGEventFlags {
        switch self {
        case .none: []
        case .shift: .maskShift
        case .option: .maskAlternate
        case .shiftOption: [.maskShift, .maskAlternate]
        }
    }
}

protocol DesktopKeyTranslating {
    func character(forKeyCode keyCode: CGKeyCode, layer: DesktopKeyLayer) -> String?
    /// True when the key starts a dead-key sequence instead of producing text.
    func isDeadKey(keyCode: CGKeyCode, layer: DesktopKeyLayer) -> Bool
}

extension DesktopKeyTranslating {
    func isDeadKey(keyCode: CGKeyCode, layer: DesktopKeyLayer) -> Bool { false }
}

/// Translates key codes using the current keyboard layout. Main-actor only, not Sendable.
struct CarbonKeyTranslator: DesktopKeyTranslating {
    private let layoutData: CFData
    private let keyboardType: UInt32

    @MainActor
    init?() {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        keyboardType = UInt32(LMGetKbdType())
    }

    func character(forKeyCode keyCode: CGKeyCode, layer: DesktopKeyLayer) -> String? {
        guard let (text, _) = translate(keyCode, layer: layer, options: OptionBits(kUCKeyTranslateNoDeadKeysMask)),
              !text.isEmpty else { return nil }
        return text
    }

    func isDeadKey(keyCode: CGKeyCode, layer: DesktopKeyLayer) -> Bool {
        guard let (text, deadKeyState) = translate(keyCode, layer: layer, options: 0) else { return false }
        return text.isEmpty && deadKeyState != 0
    }

    /// What pressing the key produces; nil when the layout cannot say.
    private func translate(
        _ keyCode: CGKeyCode,
        layer: DesktopKeyLayer,
        options: OptionBits
    ) -> (text: String, deadKeyState: UInt32)? {
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDown), layer.ucModifierState,
                keyboardType, options,
                &deadKeyState, characters.count, &length, &characters
            )
            guard status == noErr else { return nil }
            return (String(utf16CodeUnits: characters, count: length), deadKeyState)
        }
    }
}

enum DesktopKeyResolver {

    static func resolve(_ name: String, translator: (any DesktopKeyTranslating)?) throws -> (keyCode: CGKeyCode, flags: CGEventFlags) {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let code = namedKeyCodes[normalized] {
            return (code, [])
        }
        if normalized.count == 1 {
            if let translator {
                for layer in DesktopKeyLayer.allCases {
                    for code in typingKeyCodes where translator.character(forKeyCode: code, layer: layer) == normalized {
                        return (code, layer.eventFlags)
                    }
                }
            } else if let code = usCharacterKeyCodes[normalized] {
                return (code, [])
            }
            throw DesktopControlError.invalidArgument(
                "key",
                "'\(name)' cannot be typed with a single key on the current keyboard layout; use type_text for text."
            )
        }
        throw DesktopControlError.invalidArgument(
            "key",
            "unsupported key '\(name)'. Use a single character or a named key (return, tab, space, escape, delete, forward_delete, left, right, up, down, home, end, page_up, page_down, f1-f20, keypad_0-keypad_9, ...); use type_text for text."
        )
    }

    /// Canonical name of a resolved key when pressing it submits the line of a
    /// focused shell; nil for every other key press. Return (also written
    /// enter) and the keypad Enter do with any modifiers. With Control held, a
    /// terminal takes M and J as line breaks, and bash runs the line on O.
    static func submittingKeyName(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        translator: (any DesktopKeyTranslating)?
    ) -> String? {
        if let name = ["return", "keypad_enter"].first(where: { namedKeyCodes[$0] == keyCode }) {
            return name
        }
        guard flags.contains(.maskControl) else { return nil }
        return ["m", "j", "o"].first { letter in
            // On a layout that cannot type the letter (Cyrillic, Greek),
            // Control shortcuts stay on the US keys.
            let key = (try? resolve(letter, translator: translator))
                ?? (try? resolve(letter, translator: nil))
            return key?.keyCode == keyCode
        }
    }

    /// Physical key (and modifiers) that types each character on the current
    /// layout. Case-sensitive; dead keys are skipped because pressing them only
    /// starts a composition. The first match in layer order wins.
    static func typingKeyMap(translator: any DesktopKeyTranslating) -> [String: (keyCode: CGKeyCode, flags: CGEventFlags)] {
        var map: [String: (keyCode: CGKeyCode, flags: CGEventFlags)] = [:]
        for layer in DesktopKeyLayer.allCases {
            for code in typingKeyCodes {
                guard let character = translator.character(forKeyCode: code, layer: layer),
                      map[character] == nil,
                      !translator.isDeadKey(keyCode: code, layer: layer) else { continue }
                map[character] = (code, layer.eventFlags)
            }
        }
        return map
    }

    /// Key used by type_text for one character, or nil when the character must
    /// be posted as a Unicode string. Line breaks press Return and tabs press Tab.
    static func typingKey(
        for character: Character,
        keyMap: [String: (keyCode: CGKeyCode, flags: CGEventFlags)]
    ) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        switch character {
        case "\n", "\r", "\r\n": return (36, [])
        case "\t": return (48, [])
        case " ": return (49, [])
        default: return keyMap[String(character)]
        }
    }

    /// Typing keycodes searched in ascending order; return, tab and space are excluded, JIS keys come last.
    static let typingKeyCodes: [CGKeyCode] = (0...50).filter { $0 != 36 && $0 != 48 && $0 != 49 }.map { CGKeyCode($0) } + [93, 94]

    /// `CGEventKeyboardSetUnicodeString` silently drops everything after the
    /// 20th UTF-16 unit, so longer clusters are split into consecutive events.
    static let maximumUnicodeUnitsPerEvent = 20

    /// A chunk never ends on a high surrogate: splitting a surrogate pair across
    /// two events would post a lone surrogate to the target app, so such a
    /// chunk is shortened by one unit and the pair opens the next chunk.
    static func unicodeEventChunks(_ units: [UniChar]) -> [[UniChar]] {
        var chunks: [[UniChar]] = []
        var start = 0
        while start < units.count {
            var end = min(start + maximumUnicodeUnitsPerEvent, units.count)
            if end < units.count, end - start > 1, UTF16.isLeadSurrogate(units[end - 1]) {
                end -= 1
            }
            chunks.append(Array(units[start..<end]))
            start = end
        }
        return chunks
    }

    static let namedKeyCodes: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "f17": 64, "keypad_decimal": 65, "keypad_multiply": 67, "keypad_plus": 69, "keypad_clear": 71,
        "volume_up": 72, "volume_down": 73, "mute": 74, "keypad_divide": 75, "keypad_enter": 76,
        "keypad_minus": 78, "f18": 79, "f19": 80, "keypad_equals": 81, "keypad_0": 82,
        "keypad_1": 83, "keypad_2": 84, "keypad_3": 85, "keypad_4": 86, "keypad_5": 87,
        "keypad_6": 88, "keypad_7": 89, "f20": 90, "keypad_8": 91, "keypad_9": 92,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101, "f11": 103,
        "f13": 105, "f16": 106, "f14": 107, "f10": 109, "f12": 111, "f15": 113,
        "help": 114, "home": 115, "page_up": 116, "forward_delete": 117, "f4": 118, "end": 119,
        "f2": 120, "page_down": 121, "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126
    ]

    static let usCharacterKeyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50
    ]
}
