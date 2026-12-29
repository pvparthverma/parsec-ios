import Foundation

/// Keys by USB HID usage, which is what both UIKit and the host speak.
public enum Key: Int32, Sendable, CaseIterable {
    case enter = 40, escape, backspace, tab, space
    case minus, equals, leftBracket, rightBracket, backslash
    case semicolon = 51, apostrophe, backtick, comma, period, slash, capsLock
    case f1 = 58, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case printScreen = 70, scrollLock, pause, insert, home, pageUp, delete, end, pageDown
    case right = 79, left, down, up
    case control = 224, shift, alt, windows

    public var isModifier: Bool { rawValue >= Self.control.rawValue }
}

public struct Keystroke: Hashable, Sendable {
    public let code: Int32
    public let shift: Bool

    public init(code: Int32, shift: Bool = false) {
        self.code = code
        self.shift = shift
    }

    public init(_ key: Key, shift: Bool = false) { self.init(code: key.rawValue, shift: shift) }

    /// The keystroke that types a character on a US layout.
    ///
    /// The protocol carries key positions rather than text, so characters with
    /// no key of their own, such as emoji, can't be sent.
    public init?(typing character: Character) {
        if character.isNewline {
            self.init(.enter)
        } else if let letter = character.lowercased().unicodeScalars.first, character.isASCII, ("a"..."z").contains(letter) {
            self.init(code: Int32(letter.value) - 97 + 4, shift: character.isUppercase)
        } else if let known = Self.symbols[character] {
            self = known
        } else {
            return nil
        }
    }

    private static let symbols: [Character: Keystroke] = {
        var table: [Character: Keystroke] = [" ": Keystroke(.space), "\t": Keystroke(.tab)]
        for (index, pair) in zip("1234567890", "!@#$%^&*()").enumerated() {
            table[pair.0] = Keystroke(code: Int32(30 + index))
            table[pair.1] = Keystroke(code: Int32(30 + index), shift: true)
        }
        let keys: [(Key, Character, Character)] = [
            (.minus, "-", "_"), (.equals, "=", "+"), (.leftBracket, "[", "{"), (.rightBracket, "]", "}"),
            (.backslash, "\\", "|"), (.semicolon, ";", ":"), (.apostrophe, "'", "\""), (.backtick, "`", "~"),
            (.comma, ",", "<"), (.period, ".", ">"), (.slash, "/", "?"),
        ]
        for (key, plain, shifted) in keys {
            table[plain] = Keystroke(key)
            table[shifted] = Keystroke(key, shift: true)
        }
        // iOS substitutes these while typing, so turn them back into something the PC has a key for.
        for quote in "‘’" { table[quote] = Keystroke(.apostrophe) }
        for quote in "“”" { table[quote] = Keystroke(.apostrophe, shift: true) }
        for dash in "–—" { table[dash] = Keystroke(.minus) }
        return table
    }()
}

/// Tracks what's held down, so nothing is left stuck on the PC when a session is interrupted.
public struct HeldInput: Sendable {
    private var keys: Set<Int32> = []
    private var buttons: Set<MouseButton> = []

    public init() {}

    public mutating func key(_ code: Int32, down: Bool) -> ControlMessage? {
        // A second "down" for a held key is auto-repeat, and Windows expects to see it.
        if down { keys.insert(code) } else if keys.remove(code) == nil { return nil }
        return .key(code, down: down)
    }

    public mutating func button(_ button: MouseButton, down: Bool) -> ControlMessage? {
        let changed = down ? buttons.insert(button).inserted : buttons.remove(button) != nil
        return changed ? .button(button, down: down) : nil
    }

    public mutating func releaseAll() -> [ControlMessage] {
        defer {
            keys.removeAll()
            buttons.removeAll()
        }
        return keys.sorted().map { .key($0, down: false) }
            + buttons.sorted { $0.rawValue < $1.rawValue }.map { .button($0, down: false) }
    }
}
