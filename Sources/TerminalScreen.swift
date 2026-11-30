// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct TerminalScreen: View {
    let model: UbuntuModel
    var openDesktop: (() -> Void)? = nil
    var showsDesktopSetup = false

    var body: some View {
        TerminalSessionView(
            text: model.console, running: model.running, send: model.send,
            shutdown: model.shutdown, forceStop: model.forceStop,
            desktopSetup: model.running && model.desktopBoot && (showsDesktopSetup || !model.desktopReady)
                ? DesktopSetupControls(canInstall: model.canRunDesktopSetup,
                                       installing: model.desktopSetupAttempt?.environment,
                                       install: model.runDesktopSetup)
                : nil,
            openDesktop: openDesktop
        )
        .onDisappear(perform: model.checkpoint)
    }
}

struct DesktopSetupControls {
    let canInstall: Bool
    let installing: DesktopEnvironment?
    let install: (DesktopEnvironment) -> Void
}

struct TerminalSessionView: View {
    let text: String
    let running: Bool
    let send: (String) -> Void
    let shutdown: () -> Void
    let forceStop: () -> Void
    var desktopSetup: DesktopSetupControls? = nil
    var openDesktop: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var halfOpen = false
    @State private var keyboardOverride: InputMode?
    @State private var controlsExpanded = true
    @State private var inputScrollRequest = 0
    @State private var confirmForceStop = false

    private enum InputMode { case hidden, deck, system }

    var body: some View {
        GeometryReader { safeViewport in
            GeometryReader { viewport in
                session(size: viewport.size, safe: safeViewport.safeAreaInsets)
            }
            .ignoresSafeArea(.container)
        }
        .background { Color(white: 0.055).ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .confirmationDialog("Force stop Ubuntu?", isPresented: $confirmForceStop, titleVisibility: .visible) {
            Button("Force Stop", role: .destructive, action: forceStop)
        } message: {
            Text("Ubuntu may lose unsaved work.")
        }
        .onChange(of: running) { _, active in
            if !active { keyboardOverride = nil }
        }
    }

    private func session(size: CGSize, safe: EdgeInsets) -> some View {
        // Match Cast's half-open split in portrait and its overlay keyboard in landscape.
        let landscape = size.width > size.height
        let splitAtHinge = halfOpen && !landscape
        let mode = running ? keyboardOverride ?? (splitAtHinge ? .deck : .hidden) : .hidden
        let heights = keyboardHeights(size: size, safe: safe, splitAtHinge: splitAtHinge)
        let dockHeight: CGFloat = mode == .deck ? heights.panel : mode == .system ? 44 : 0
        let overlaysConsole = mode == .deck && landscape
        let consoleHeight = overlaysConsole ? size.height : max(1, size.height - dockHeight)
        let controlsClearance = dockHeight == 0 ? max(safe.bottom, 12) : 8
        let controlsBottom = dockHeight + controlsClearance
        let textBottom = controlsClearance + 52 + (overlaysConsole ? dockHeight : 0)
        let textTop = max(safe.top, 16) + (desktopSetup == nil ? 0 : 62)

        return ZStack(alignment: .bottomTrailing) {
            ConsoleView(
                text: text, showSystemKeyboard: mode == .system,
                inputScrollRequest: inputScrollRequest,
                insets: UIEdgeInsets(
                    top: textTop, left: max(safe.leading, 12),
                    bottom: textBottom,
                    right: max(safe.trailing, 12)
                ),
                send: typeInConsole
            ) { folded in
                if halfOpen != folded {
                    keyboardOverride = nil
                    halfOpen = folded
                }
            }
            .frame(width: size.width, height: consoleHeight)
            .frame(maxHeight: .infinity, alignment: .top)

            if let desktopSetup {
                desktopSetupBanner(desktopSetup)
                    .padding(.top, max(safe.top, 10))
                    .padding(.horizontal, max(12, safe.leading, safe.trailing))
                    .frame(maxHeight: .infinity, alignment: .top)
            }

            if mode == .deck {
                TerminalKeyboardDeck(height: heights.keys, send: typeInConsole) {
                    keyboardOverride = .system
                } hideKeyboard: {
                    keyboardOverride = .hidden
                }
                .padding(.leading, safe.leading)
                .padding(.trailing, safe.trailing)
                .frame(height: dockHeight, alignment: .top)
                .background(Color(white: 0.11).opacity(overlaysConsole ? 0.93 : 1))
            } else if mode == .system {
                TerminalShortcutBar(keyAction: { key, modifiers in
                    if let text = key.text(for: modifiers) { typeInConsole(text) }
                }) {
                    EmptyView()
                } switchKeyboard: {
                    Button("Terminal Keyboard", systemImage: "keyboard") { keyboardOverride = .deck }
                        .labelStyle(.iconOnly)
                } hide: {
                    Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") {
                        keyboardOverride = .hidden
                    }
                    .labelStyle(.iconOnly)
                }
                .frame(maxWidth: 840)
                .padding(.leading, max(safe.leading, 8))
                .padding(.trailing, max(safe.trailing, 8))
                .frame(maxWidth: .infinity)
                .frame(height: dockHeight)
                .background(Color(white: 0.11))
            }

            floatingControls(mode: mode)
                .padding(.trailing, max(safe.trailing, 12) + 4)
                .padding(.bottom, controlsBottom)
        }
    }

    private func typeInConsole(_ input: String) {
        inputScrollRequest &+= 1
        send(input)
    }

    private func desktopSetupBanner(_ setup: DesktopSetupControls) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(setup.installing.map { "Installing \($0.title)…" } ?? "Desktop setup")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if setup.installing == nil {
                    Text(setup.canInstall ? "Choose a desktop environment." : "Sign in to Ubuntu to continue.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if setup.installing != nil {
                ProgressView()
            } else {
                Menu("Install Desktop") {
                    ForEach(DesktopEnvironment.allCases, id: \.self) { environment in
                        Button(environment.title) { setup.install(environment) }
                    }
                }
                    .buttonStyle(.glassProminent)
                    .disabled(!setup.canInstall)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .glassEffect(.regular.tint(.black.opacity(0.55)), in: RoundedRectangle(cornerRadius: 14))
    }

    private func floatingControls(mode: InputMode) -> some View {
        HStack(spacing: 4) {
            if controlsExpanded {
                if running {
                    Button {
                        keyboardOverride = mode == .hidden ? .deck : .hidden
                    } label: {
                        controlIcon(mode == .hidden ? "keyboard" : "keyboard.chevron.compact.down")
                    }
                    .accessibilityLabel(mode == .hidden ? "Show Keyboard" : "Hide Keyboard")
                    .accessibilityIdentifier("terminal.keyboard.toggle")
                }

                Menu {
                    if running {
                        Button("Follow Hinge Automatically", systemImage: "laptopcomputer") { keyboardOverride = nil }
                        Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { keyboardOverride = .hidden }
                        Button("iOS Keyboard", systemImage: "keyboard") { keyboardOverride = .system }
                        if let openDesktop {
                            Button("Open Desktop", systemImage: "desktopcomputer", action: openDesktop)
                        }
                        if desktopSetup != nil {
                            Menu("Enter Setup Command", systemImage: "text.cursor") {
                                ForEach(DesktopEnvironment.allCases, id: \.self) { environment in
                                    Button(environment.title) {
                                        typeInConsole(GuestDisk.desktopSetupCommand(for: environment))
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    Button("Hide Controls", systemImage: "rectangle.dashed") { controlsExpanded = false }
                    if running {
                        Divider()
                        Button("Shut Down Ubuntu", systemImage: "power", action: shutdown)
                        Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                    }
                    Button("Back to Ubuntu iOS", systemImage: "chevron.backward") { dismiss() }
                } label: {
                    controlIcon("ellipsis")
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Ubuntu Options")
                .accessibilityIdentifier("terminal.session.options")
            } else {
                Button { controlsExpanded = true } label: { controlIcon("ellipsis") }
                    .accessibilityLabel("Show Ubuntu Controls")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(2)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.13)) }
        .opacity(controlsExpanded ? 1 : 0.68)
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }

    private func keyboardHeights(size: CGSize, safe: EdgeInsets, splitAtHinge: Bool) -> (keys: CGFloat, panel: CGFloat) {
        let width = min(max(1, size.width - safe.leading - safe.trailing), 840)
        let row = min(max(width / 14.5 * 1.35, 30), 47)
        let ideal = row * 5 + 78
        let panel = splitAtHinge ? (size.height / 2).rounded() : min(ideal + safe.bottom, size.height * 0.62)
        let available = max(0, panel - safe.bottom)
        let keys = splitAtHinge ? available : min(ideal, available)
        return (keys, panel)
    }
}

private struct ConsoleView: UIViewRepresentable {
    let text: String
    let showSystemKeyboard: Bool
    let inputScrollRequest: Int
    let insets: UIEdgeInsets
    let send: (String) -> Void
    let onPostureChange: (Bool) -> Void

    func makeUIView(context: Context) -> ConsoleSurface { ConsoleSurface() }

    func updateUIView(_ view: ConsoleSurface, context: Context) {
        view.send = send
        view.onPostureChange = onPostureChange
        view.update(text: text, insets: insets, inputScrollRequest: inputScrollRequest)
        view.setSystemKeyboardVisible(showSystemKeyboard)
    }
}

private final class ConsoleSurface: UIView, UIKeyInput, UITextViewDelegate {
    private let output = UITextView(usingTextLayoutManager: false)
    private var wantsSystemKeyboard = false
    private var lastInputScrollRequest = 0
    private var followsOutput = true
    private var updatingViewport = false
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
        output.contentInsetAdjustmentBehavior = .never
        output.backgroundColor = UIColor(white: 0.055, alpha: 1)
        output.textColor = UIColor(white: 0.92, alpha: 1)
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.accessibilityLabel = "Guest console output"
        output.delegate = self
        addSubview(output)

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

    override func layoutSubviews() {
        super.layoutSubviews()
        guard output.frame != bounds else { return }
        updateViewport { output.frame = bounds }
    }

    func update(text: String, insets: UIEdgeInsets, inputScrollRequest: Int) {
        let typed = inputScrollRequest != lastInputScrollRequest
        lastInputScrollRequest = inputScrollRequest
        let textChanged = output.text != text
        let insetsChanged = output.textContainerInset != insets
        let returnToPrompt = typed && (!followsOutput || output.contentOffset.y != bottomOffset || output.isDecelerating)
        guard textChanged || insetsChanged || returnToPrompt else { return }

        updateViewport {
            if typed {
                if output.isDecelerating { output.stopScrollingAndZooming() }
                followsOutput = true
            }
            if textChanged { updateTranscript(text) }
            if insetsChanged { output.textContainerInset = insets }
        }
    }

    private func updateTranscript(_ text: String) {
        let storage = output.textStorage
        guard storage.length > 0 else {
            output.text = text
            return
        }

        // Guest echo usually changes only the last line. Keep the already
        // laid-out prefix and edit at Unicode scalar boundaries.
        var sharedLength = 0
        for (old, new) in zip(storage.string.unicodeScalars, text.unicodeScalars) {
            guard old == new else { break }
            sharedLength += old.value > 0xFFFF ? 2 : 1
        }
        let range = NSRange(location: sharedLength, length: storage.length - sharedLength)
        storage.replaceCharacters(in: range, with: (text as NSString).substring(from: sharedLength))
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !updatingViewport, scrollView.isDragging || scrollView.isDecelerating else { return }
        followsOutput = isNearBottom
    }

    private var isNearBottom: Bool { bottomOffset - output.contentOffset.y <= 28 }

    private var bottomOffset: CGFloat {
        max(0, output.contentSize.height - output.bounds.height)
    }

    private func updateViewport(_ update: () -> Void) {
        let previousOffset = output.contentOffset
        updatingViewport = true
        defer { updatingViewport = false }
        UIView.performWithoutAnimation {
            update()
            guard !output.bounds.isEmpty else { return }
            // Resolve line wrapping before moving to the bottom. Scrolling to a
            // character would also move the view before its final height is known.
            output.layoutManager.ensureLayout(for: output.textContainer)
            output.layoutIfNeeded()
            let y = followsOutput ? bottomOffset : min(previousOffset.y, bottomOffset)
            let target = CGPoint(x: previousOffset.x, y: y)
            if output.contentOffset != target { output.setContentOffset(target, animated: false) }
        }
    }
}
