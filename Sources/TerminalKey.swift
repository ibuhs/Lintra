// SPDX-License-Identifier: GPL-2.0-or-later

struct TerminalModifiers: OptionSet, Hashable {
    let rawValue: UInt8

    static let shift = Self(rawValue: 1 << 0)
    static let alt = Self(rawValue: 1 << 1)
    static let control = Self(rawValue: 1 << 2)
    static let capsLock = Self(rawValue: 1 << 3)
    static let superKey = Self(rawValue: 1 << 4)

    var xtermParameter: Int { Int(rawValue & 7) + 1 }
}

enum TerminalKey: Equatable {
    case character(String, shifted: String)
    case escape, tab, backspace, enter
    case up, down, left, right, home, end, pageUp, pageDown, delete
    case function(Int)
    case modifier(TerminalModifiers)

    func text(for modifiers: TerminalModifiers) -> String? {
        let escape = "\u{1B}"
        let altPrefix = modifiers.contains(.alt) ? escape : ""
        let parameter = modifiers.xtermParameter
        switch self {
        case .modifier:
            return nil
        case let .character(base, shifted):
            let value = character(base, shifted: shifted, modifiers: modifiers)
            return altPrefix + (modifiers.contains(.control) ? Self.controlText(value) : value)
        case .escape:
            return altPrefix + escape
        case .tab:
            return modifiers.contains(.shift) ? altPrefix + escape + "[Z" : altPrefix + "\t"
        case .backspace:
            return altPrefix + (modifiers.contains(.control) ? "\u{08}" : "\u{7F}")
        case .enter:
            return altPrefix + (modifiers.contains(.control) ? "\n" : "\r")
        case .up, .down, .left, .right, .home, .end:
            let final: String
            switch self {
            case .up: final = "A"
            case .down: final = "B"
            case .right: final = "C"
            case .left: final = "D"
            case .home: final = "H"
            default: final = "F"
            }
            return escape + (parameter == 1 ? "[" : "[1;\(parameter)") + final
        case .pageUp, .pageDown, .delete:
            let code = self == .pageUp ? 5 : self == .pageDown ? 6 : 3
            return escape + (parameter == 1 ? "[\(code)~" : "[\(code);\(parameter)~")
        case .function(let number):
            guard (1...12).contains(number) else { return nil }
            if number <= 4 {
                let final = ["P", "Q", "R", "S"][number - 1]
                return escape + (parameter == 1 ? "O" : "[1;\(parameter)") + final
            }
            let code = [15, 17, 18, 19, 20, 21, 23, 24][number - 5]
            return escape + (parameter == 1 ? "[\(code)~" : "[\(code);\(parameter)~")
        }
    }

    func character(_ base: String, shifted: String, modifiers: TerminalModifiers) -> String {
        let isLetter = base != shifted && base.uppercased() == shifted
        let uppercase = modifiers.contains(.shift) != (isLetter && modifiers.contains(.capsLock))
        return uppercase ? shifted : base
    }

    private static func controlText(_ value: String) -> String {
        switch value {
        case " ", "2": return "\0"
        case "3": return "\u{1B}"
        case "4": return "\u{1C}"
        case "5": return "\u{1D}"
        case "6": return "\u{1E}"
        case "7", "/": return "\u{1F}"
        case "8", "?": return "\u{7F}"
        default:
            let bytes = value.uppercased().utf8
            guard bytes.count == 1, let ascii = bytes.first, (64...95).contains(ascii) else { return value }
            return String(UnicodeScalar(ascii & 31))
        }
    }
}
