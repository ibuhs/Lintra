// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct TerminalScreen: View {
    let model: UbuntuModel

    var body: some View {
        TerminalSessionView(
            text: model.console, running: model.running, send: model.send,
            shutdown: model.shutdown, forceStop: model.forceStop
        )
    }
}

struct TerminalSessionView: View {
    let text: String
    let running: Bool
    let send: (String) -> Void
    let shutdown: () -> Void
    let forceStop: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var halfOpen = false
    @State private var keyboardOverride: InputMode?
    @State private var confirmForceStop = false

    private enum InputMode { case hidden, deck, system }

    var body: some View {
        GeometryReader { window in
            // Like Cast, follow the hinge in the tall orientation and use a compact dock in landscape.
            let splitAtHinge = halfOpen && window.size.height >= window.size.width
            let mode = running ? keyboardOverride ?? (splitAtHinge ? .deck : .hidden) : .hidden
            NavigationStack {
                GeometryReader { viewport in
                    VStack(spacing: 0) {
                        ConsoleView(text: text, showSystemKeyboard: mode == .system, send: send) { folded in
                            if halfOpen != folded {
                                keyboardOverride = nil
                                halfOpen = folded
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if mode == .deck {
                            let heights = keyboardHeights(viewport: viewport, window: window, splitAtHinge: splitAtHinge)
                            TerminalKeyboardDeck(height: heights.keys, send: send) {
                                keyboardOverride = .system
                            } hideKeyboard: {
                                keyboardOverride = .hidden
                            }
                            .frame(height: heights.panel)
                        } else if mode == .system {
                            TerminalShortcutBar(send: send) {
                                EmptyView()
                            } switchKeyboard: {
                                Button("Terminal Keyboard", systemImage: "keyboard", action: showDeck)
                                    .labelStyle(.iconOnly)
                            } hide: {
                                Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") {
                                    keyboardOverride = .hidden
                                }
                                .labelStyle(.iconOnly)
                            }
                            .frame(maxWidth: 840)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                            .background(Color(white: 0.11))
                        }
                    }
                }
                .navigationTitle("Ubuntu Console")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button(mode == .hidden ? "Show Keyboard" : "Hide Keyboard", systemImage: "keyboard") {
                            keyboardOverride = mode == .hidden ? .deck : .hidden
                        }
                        .disabled(!running)
                        .accessibilityIdentifier("terminal.keyboard.toggle")
                        Menu("Power", systemImage: "power") {
                            Button("Shut Down", systemImage: "power", action: shutdown)
                            Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                        }
                        .disabled(!running)
                    }
                }
                .confirmationDialog("Force stop Ubuntu?", isPresented: $confirmForceStop, titleVisibility: .visible) {
                    Button("Force Stop", role: .destructive, action: forceStop)
                } message: {
                    Text("Ubuntu may lose unsaved work.")
                }
            }
        }
        .onChange(of: running) { _, active in
            if !active { keyboardOverride = nil }
        }
    }

    private func showDeck() { keyboardOverride = .deck }

    private func keyboardHeights(viewport: GeometryProxy, window: GeometryProxy, splitAtHinge: Bool) -> (keys: CGFloat, panel: CGFloat) {
        let width = min(viewport.size.width, 840)
        let row = min(max(width / 14.5 * 1.35, 30), 47)
        // Keep room for the console in landscape and in small iPad windows.
        let keys = min(row * 5 + 78, viewport.size.height * 0.64)
        guard splitAtHinge else { return (keys, keys) }

        let windowFrame = window.frame(in: .global)
        let hingeY = windowFrame.midY + (window.safeAreaInsets.bottom - window.safeAreaInsets.top) / 2
        let panel = max(keys, viewport.frame(in: .global).maxY - hingeY)
        return (keys, panel)
    }
}

private struct ConsoleView: UIViewRepresentable {
    let text: String
    let showSystemKeyboard: Bool
    let send: (String) -> Void
    let onPostureChange: (Bool) -> Void

    func makeUIView(context: Context) -> ConsoleSurface { ConsoleSurface() }

    func updateUIView(_ view: ConsoleSurface, context: Context) {
        view.send = send
        view.onPostureChange = onPostureChange
        view.update(text: text)
        view.setSystemKeyboardVisible(showSystemKeyboard)
    }
}

private final class ConsoleSurface: UIView, UIKeyInput {
    private let output = UITextView()
    private var wantsSystemKeyboard = false
    var send: ((String) -> Void)?
    var onPostureChange: ((Bool) -> Void)?

    override var canBecomeFirstResponder: Bool { wantsSystemKeyboard }
    var hasText: Bool { true }
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var keyboardType: UIKeyboardType = .default
    var smartDashesType: UITextSmartDashesType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    override init(frame: CGRect) {
        super.init(frame: frame)
        output.isEditable = false
        output.isSelectable = true
        output.keyboardDismissMode = .none
        output.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        output.backgroundColor = UIColor(white: 0.055, alpha: 1)
        output.textColor = UIColor(white: 0.92, alpha: 1)
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.accessibilityLabel = "Guest console output"
        output.translatesAutoresizingMaskIntoConstraints = false
        addSubview(output)
        NSLayoutConstraint.activate([
            output.leadingAnchor.constraint(equalTo: leadingAnchor),
            output.trailingAnchor.constraint(equalTo: trailingAnchor),
            output.topAnchor.constraint(equalTo: topAnchor),
            output.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        if #available(iOS 27.1, *) {
            addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.onPostureChange?(update.hinge?.status == .partiallyOpen)
            })
        }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, wantsSystemKeyboard { updateSystemKeyboard() }
    }

    func setSystemKeyboardVisible(_ visible: Bool) {
        guard visible != wantsSystemKeyboard else { return }
        wantsSystemKeyboard = visible
        updateSystemKeyboard()
    }

    private func updateSystemKeyboard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            if self.wantsSystemKeyboard, !self.isFirstResponder { self.becomeFirstResponder() }
            if !self.wantsSystemKeyboard, self.isFirstResponder { self.resignFirstResponder() }
        }
    }

    func insertText(_ text: String) { send?(text.replacingOccurrences(of: "\n", with: "\r")) }
    func deleteBackward() { send?("\u{7F}") }

    private static let navigationKeys: [String: TerminalKey] = [
        UIKeyCommand.inputEscape: .escape, "\t": .tab,
        UIKeyCommand.inputUpArrow: .up, UIKeyCommand.inputDownArrow: .down,
        UIKeyCommand.inputLeftArrow: .left, UIKeyCommand.inputRightArrow: .right,
        UIKeyCommand.inputHome: .home, UIKeyCommand.inputEnd: .end,
        UIKeyCommand.inputPageUp: .pageUp, UIKeyCommand.inputPageDown: .pageDown
    ]

    override var keyCommands: [UIKeyCommand]? {
        let navigation = Self.navigationKeys.keys.map { makeKeyCommand($0, modifiers: []) }
        let control = "abcdefghijklmnopqrstuvwxyz".map { makeKeyCommand(String($0), modifiers: .control) }
        return navigation + control
    }

    private func makeKeyCommand(_ input: String, modifiers: UIKeyModifierFlags) -> UIKeyCommand {
        let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(handleKeyCommand(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func handleKeyCommand(_ command: UIKeyCommand) {
        guard let input = command.input else { return }
        let key = Self.navigationKeys[input] ?? .character(input, shifted: input.uppercased())
        let modifiers: TerminalModifiers = command.modifierFlags.contains(.control) ? .control : []
        if let text = key.text(for: modifiers) { send?(text) }
    }

    func update(text: String) {
        guard output.text != text else { return }
        let wasAtBottom = output.contentOffset.y + output.bounds.height >= output.contentSize.height - 28
        let offset = output.contentOffset
        output.text = text
        if wasAtBottom && !text.isEmpty {
            let length = (text as NSString).length
            output.scrollRangeToVisible(NSRange(location: length, length: 0))
        } else {
            output.setContentOffset(offset, animated: false)
        }
    }
}
