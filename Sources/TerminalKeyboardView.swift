// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import CoreTransferable

struct KeyboardPasteButton: View {
    let paste: (String) -> Void

    var body: some View {
        PasteButton(payloadType: ClipboardText.self) { items in
            if let text = items.first?.value, !text.isEmpty { paste(text) }
        }
        .accessibilityLabel("Paste")
        .accessibilityHint("Pastes text from the iOS clipboard into the guest")
    }

    private struct ClipboardText: Transferable {
        let value: String

        static var transferRepresentation: some TransferRepresentation {
            ProxyRepresentation(importing: { (text: String) in Self(value: text) })
            ProxyRepresentation(importing: { (url: URL) in Self(value: url.absoluteString) })
        }
    }
}

struct TerminalKeyboardDeck<Clipboard: View>: View {
    let height: CGFloat
    let keyAction: (TerminalKey, TerminalModifiers) -> Void
    @ViewBuilder let clipboard: () -> Clipboard
    let useSystemKeyboard: () -> Void
    @State private var functionRow = false

    var body: some View {
        VStack(spacing: 6) {
            TerminalShortcutBar(keyAction: keyAction, clipboard: clipboard) {
                Button("Fn") { functionRow.toggle() }
                    .accessibilityLabel("Function keys")
                    .accessibilityAddTraits(functionRow ? .isSelected : [])
                    .background(functionRow ? .white.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 7))
            } switchKeyboard: {
                Button("iOS Keyboard", systemImage: "keyboard", action: useSystemKeyboard)
                    .labelStyle(.iconOnly)
            } hide: {
                EmptyView()
            }
            TerminalKeyboardGrid(functionRow: functionRow, keyAction: keyAction)
                .frame(height: max(0, height - 58))
        }
        .frame(maxWidth: 840)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

struct TerminalShortcutBar<Clipboard: View, Function: View, SwitchKeyboard: View, Hide: View>: View {
    let keyAction: (TerminalKey, TerminalModifiers) -> Void
    @ViewBuilder let clipboard: () -> Clipboard
    @ViewBuilder let function: () -> Function
    @ViewBuilder let switchKeyboard: () -> SwitchKeyboard
    @ViewBuilder let hide: () -> Hide

    var body: some View {
        HStack(spacing: 5) {
            clipboard()
                .labelStyle(.iconOnly)
                .fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    shortcut("Esc", .escape)
                    shortcut("Tab", .tab)
                    shortcut("Ctrl+C", .character("c", shifted: "C"), modifiers: .control)
                    shortcut("Ctrl+D", .character("d", shifted: "D"), modifiers: .control)
                    shortcut("↑", .up)
                    shortcut("↓", .down)
                    shortcut("←", .left)
                    shortcut("→", .right)
                    shortcut("Home", .home)
                    shortcut("End", .end)
                    shortcut("PgUp", .pageUp)
                    shortcut("PgDn", .pageDown)
                }
            }
            .scrollIndicators(.hidden)
            function()
            switchKeyboard()
            hide()
        }
        .font(.system(.footnote, design: .monospaced).weight(.semibold))
        .buttonStyle(TerminalShortcutStyle())
        .foregroundStyle(.white)
    }

    private func shortcut(_ label: String, _ key: TerminalKey, modifiers: TerminalModifiers = []) -> some View {
        Button(label) { keyAction(key, modifiers) }
    }
}

private struct TerminalShortcutStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .frame(minWidth: 32, minHeight: 34)
            .background(.white.opacity(configuration.isPressed ? 0.35 : 0.13), in: RoundedRectangle(cornerRadius: 7))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct TerminalKeyboardGrid: UIViewRepresentable {
    let functionRow: Bool
    let keyAction: (TerminalKey, TerminalModifiers) -> Void

    func makeUIView(context: Context) -> TerminalKeyGridView { TerminalKeyGridView() }

    func updateUIView(_ view: TerminalKeyGridView, context: Context) {
        view.keyAction = keyAction
        view.showsFunctionRow = functionRow
    }

    static func dismantleUIView(_ view: TerminalKeyGridView, coordinator: Void) {
        view.reset()
    }
}

private final class TerminalKeyGridView: UIView {
    private enum Latch { case held, once, locked }

    private struct Key {
        let action: TerminalKey
        var label: String? = nil
        var symbol: String? = nil
        var width: CGFloat = 1
        var repeats = false
    }

    private final class KeyButton: UIButton {
        let key: Key
        var activate: (() -> Void)?

        init(_ key: Key) {
            self.key = key
            super.init(frame: .zero)
            layer.cornerRadius = 6
            layer.cornerCurve = .continuous
            tintColor = .white
            titleLabel?.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            titleLabel?.numberOfLines = 2
            titleLabel?.textAlignment = .center
            titleLabel?.adjustsFontSizeToFitWidth = true
            titleLabel?.minimumScaleFactor = 0.55
            setTitleColor(.white, for: .normal)
            accessibilityTraits = .keyboardKey
            isExclusiveTouch = false
        }

        required init?(coder: NSCoder) { nil }

        override func accessibilityActivate() -> Bool {
            activate?()
            return true
        }
    }

    var keyAction: ((TerminalKey, TerminalModifiers) -> Void)?
    var showsFunctionRow = false {
        didSet { if oldValue != showsFunctionRow { rebuild() } }
    }

    private var rows = [[KeyButton]]()
    private var pressed = Set<ObjectIdentifier>()
    private var modifiers = [TerminalModifiers: Latch]()
    private var modifierBeforeTouch = [TerminalModifiers: Latch]()
    private var usedWhileHeld = Set<TerminalModifiers>()
    private var repeatTask: Task<Void, Never>?
    private var repeatingKey: ObjectIdentifier?
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { reset() }
    }

    func reset() {
        stopRepeating()
        pressed.removeAll()
        modifiers.removeAll()
        modifierBeforeTouch.removeAll()
        usedWhileHeld.removeAll()
        refresh()
    }

    private static func characters(_ base: String, shifted: String) -> [Key] {
        zip(base, shifted).map { Key(action: .character(String($0), shifted: String($1)), repeats: true) }
    }

    private func rebuild() {
        for button in rows.joined() { button.removeFromSuperview() }
        reset()
        let k = Self.characters
        let numberRow: [Key] = showsFunctionRow
            ? (1...12).map { Key(action: .function($0), label: "F\($0)", width: 13.0 / 12) }
                + [Key(action: .delete, label: "Delete", symbol: "delete.forward", width: 1.5, repeats: true)]
            : k("`1234567890-=", "~!@#$%^&*()_+")
                + [Key(action: .backspace, label: "Backspace", symbol: "delete.backward", width: 1.5, repeats: true)]
        let keys: [[Key]] = [
            numberRow,
            [Key(action: .tab, label: "Tab", symbol: "arrow.right.to.line", width: 1.5)]
                + k("qwertyuiop[]\\", "QWERTYUIOP{}|"),
            [Key(action: .modifier(.capsLock), label: "Caps Lock", symbol: "capslock", width: 1.75)]
                + k("asdfghjkl;'", "ASDFGHJKL:\"")
                + [Key(action: .enter, label: "Return", symbol: "return", width: 1.75)],
            [Key(action: .modifier(.shift), label: "Shift", symbol: "shift", width: 2)]
                + k("zxcvbnm,./", "ZXCVBNM<>?")
                + [Key(action: .modifier(.alt), label: "Alt", width: 2)],
            [
                Key(action: .modifier(.control), label: "Ctrl", width: 1.5),
                Key(action: .character(" ", shifted: " "), label: "Space", width: 6, repeats: true),
                Key(action: .left, label: "Left", symbol: "arrowtriangle.left.fill", repeats: true),
                Key(action: .up, label: "Up", symbol: "arrowtriangle.up.fill", repeats: true),
                Key(action: .down, label: "Down", symbol: "arrowtriangle.down.fill", repeats: true),
                Key(action: .right, label: "Right", symbol: "arrowtriangle.right.fill", repeats: true)
            ]
        ]
        rows = keys.map { row in row.map(makeButton) }
        refresh()
        setNeedsLayout()
    }

    private func makeButton(_ key: Key) -> KeyButton {
        let button = KeyButton(key)
        button.addTarget(self, action: #selector(press(_:)), for: .touchDown)
        button.addTarget(self, action: #selector(release(_:)), for: .touchUpInside)
        button.addTarget(self, action: #selector(cancel(_:)), for: [.touchUpOutside, .touchCancel, .touchDragExit])
        button.activate = { [weak self, weak button] in
            guard let self, let button else { return }
            self.press(button)
            self.release(button)
        }
        if case let .character(base, _) = key.action {
            button.accessibilityIdentifier = "terminal.key.\(key.label ?? base)"
        } else if let label = key.label {
            button.accessibilityIdentifier = "terminal.key.\(label)"
        }
        addSubview(button)
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = bounds.width < 400 ? 3 : 5
        let rowHeight = max(0, (bounds.height - gap * 4) / 5)
        for (index, row) in rows.enumerated() {
            let width = max(0, bounds.width - gap * CGFloat(row.count - 1))
            let unit = width / row.reduce(0) { $0 + $1.key.width }
            var x: CGFloat = 0
            for button in row {
                let keyWidth = unit * button.key.width
                let pointSize = min(19, max(8, min(rowHeight * 0.43, unit * 0.65)))
                button.frame = CGRect(x: x, y: CGFloat(index) * (rowHeight + gap), width: keyWidth, height: rowHeight).integral
                button.titleLabel?.font = .monospacedSystemFont(ofSize: pointSize, weight: .medium)
                if let symbol = button.key.symbol {
                    let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
                    button.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
                }
                x += keyWidth + gap
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self else { return hit }
        // Small gaps keep the keys visually distinct without creating dead spots.
        return rows.joined().min {
            distance(from: point, to: $0.frame) < distance(from: point, to: $1.frame)
        } ?? self
    }

    private func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX),
              max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    private var activeModifiers: TerminalModifiers {
        modifiers.keys.reduce(into: TerminalModifiers()) { $0.insert($1) }
    }

    @objc private func press(_ button: KeyButton) {
        let identifier = ObjectIdentifier(button)
        guard pressed.insert(identifier).inserted else { return }
        feedback.impactOccurred()
        if case .modifier(let modifier) = button.key.action {
            modifierBeforeTouch[modifier] = modifiers[modifier]
            modifiers[modifier] = .held
        } else {
            stopRepeating()
            let action = button.key.action
            let modifiersAtPress = activeModifiers
            keyAction?(action, modifiersAtPress)
            for (modifier, latch) in modifiers {
                if latch == .held { usedWhileHeld.insert(modifier) }
                if latch == .once { modifiers.removeValue(forKey: modifier) }
            }
            if button.key.repeats { startRepeating(action, modifiers: modifiersAtPress, key: identifier) }
        }
        refresh()
    }

    @objc private func release(_ button: KeyButton) { endPress(button, cancelled: false) }
    @objc private func cancel(_ button: KeyButton) { endPress(button, cancelled: true) }

    private func endPress(_ button: KeyButton, cancelled: Bool) {
        let identifier = ObjectIdentifier(button)
        guard pressed.remove(identifier) != nil else { return }
        if repeatingKey == identifier { stopRepeating() }
        if case .modifier(let modifier) = button.key.action {
            let previous = modifierBeforeTouch.removeValue(forKey: modifier)
            let used = usedWhileHeld.remove(modifier) != nil
            if cancelled {
                modifiers[modifier] = previous
            } else if used {
                modifiers[modifier] = previous == .locked ? .locked : nil
            } else {
                switch previous {
                case nil: modifiers[modifier] = modifier == .capsLock ? .locked : .once
                case .once: modifiers[modifier] = .locked
                case .locked, .held: modifiers.removeValue(forKey: modifier)
                }
            }
        }
        refresh()
    }

    private func startRepeating(_ action: TerminalKey, modifiers: TerminalModifiers, key: ObjectIdentifier) {
        repeatingKey = key
        repeatTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(410))
                while !Task.isCancelled {
                    guard let keyAction = self?.keyAction else { return }
                    keyAction(action, modifiers)
                    try await Task.sleep(for: .milliseconds(65))
                }
            } catch {
                // Releasing the key or closing the keyboard cancels the repeat.
            }
        }
    }

    private func stopRepeating() {
        repeatTask?.cancel()
        repeatTask = nil
        repeatingKey = nil
    }

    private func refresh() {
        let active = activeModifiers
        for button in rows.joined() {
            let key = button.key
            let down = pressed.contains(ObjectIdentifier(button))
            let latch: Latch?
            if case .modifier(let modifier) = key.action { latch = modifiers[modifier] }
            else { latch = nil }
            if down || latch != nil {
                button.backgroundColor = latch == .locked ? UIColor(red: 0.69, green: 0.24, blue: 0.11, alpha: 1) : UIColor(white: 0.39, alpha: 1)
            } else {
                button.backgroundColor = UIColor(white: 0.24, alpha: 1)
            }
            button.accessibilityValue = latch == .locked ? "Locked" : latch == nil ? nil : "On"
            let title: String
            if case let .character(base, shifted) = key.action {
                if key.label == "Space" { title = "" }
                else if key.width == 1 && base.uppercased() != shifted { title = "\(shifted)\n\(base)" }
                else { title = key.action.character(base, shifted: shifted, modifiers: active) }
                button.accessibilityLabel = key.label ?? key.action.character(base, shifted: shifted, modifiers: active)
            } else {
                title = key.symbol == nil ? key.label ?? "" : ""
                button.accessibilityLabel = key.label
            }
            button.setTitle(title, for: .normal)
        }
    }
}
