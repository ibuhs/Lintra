// SPDX-License-Identifier: GPL-2.0-or-later

@main
enum TerminalKeysTest {
    static func main() {
        let c = TerminalKey.character("c", shifted: "C")
        let two = TerminalKey.character("2", shifted: "@")
        assert(c.text(for: []) == "c")
        assert(c.text(for: [.shift]) == "C")
        assert(c.text(for: [.capsLock]) == "C")
        assert(c.text(for: [.shift, .capsLock]) == "c")
        assert(two.text(for: [.capsLock]) == "2")
        assert(c.text(for: [.control]) == "\u{03}")
        assert(c.text(for: [.alt, .control]) == "\u{1B}\u{03}")
        assert(two.text(for: [.control]) == "\0")
        assert(TerminalKey.enter.text(for: []) == "\r")
        assert(TerminalKey.backspace.text(for: []) == "\u{7F}")
        assert(TerminalKey.tab.text(for: [.shift]) == "\u{1B}[Z")
        assert(TerminalKey.up.text(for: []) == "\u{1B}[A")
        assert(TerminalKey.left.text(for: [.control, .alt]) == "\u{1B}[1;7D")
        assert(TerminalKey.function(1).text(for: []) == "\u{1B}OP")
        assert(TerminalKey.function(12).text(for: [.alt]) == "\u{1B}[24;3~")
        assert(TerminalKey.delete.text(for: [.shift]) == "\u{1B}[3;2~")
        assert(TerminalKey.modifier(.shift).text(for: []) == nil)
        assert(!GuestPassword.isValid("123"))
        assert(GuestPassword.isValid("1234"))
        assert(GuestPassword.isValid("🍎🍏🍊🍋"))
        assert(!GuestPassword.isValid("🍎🍏🍊"))
        assert(!GuestPassword.isValid("12\u{0}4"))
        assert(GuestPassword.isValid(String(repeating: "a", count: 72)))
        assert(!GuestPassword.isValid(String(repeating: "a", count: 73)))
        print("Terminal key encoding and guest password validation passed.")
    }
}
