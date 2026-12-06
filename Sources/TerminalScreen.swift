// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct TerminalScreen: View {
    let model: UbuntuModel
    var openDesktop: (() -> Void)? = nil
    var showsDesktopSetup = false
    var setupOption: DesktopSetupOption?
    var openSharing: (() -> Void)? = nil

    private var accountRename: AccountRenameControls? {
        model.accountRename.map { request in
            AccountRenameControls(request: request, canSubmit: model.canSubmitAccountRename,
                                  usesRootShell: model.activeRelease == .arch,
                                  submit: model.submitAccountRename, cancel: model.cancelAccountRename)
        }
    }

    private var desktopLogAction: (() -> Void)? {
        guard model.running, model.desktopBoot, model.desktopReady, model.showsUbuntuDesktopOptions else { return nil }
        return { model.showDesktopLog() }
    }

    var body: some View {
        TerminalSessionView(
            text: model.console, running: model.running, send: model.send, paste: model.pasteConsoleText,
            shutdown: model.shutdown, forceStop: model.forceStop,
            waitingForLoginPassword: model.waitingForLoginPassword,
            diskResizeStatus: model.steamFrameDiskSessionStatus,
            accountRename: accountRename,
            canChangeGuestPassword: model.canChangeGuestPassword,
            desktopSetup: model.running && model.desktopBoot && model.activeRelease?.desktopOptions.isEmpty == false && (showsDesktopSetup || !model.desktopReady)
                ? DesktopSetupControls(canRun: model.canRunDesktopSetup,
                                       configured: model.desktopConfigured, release: model.activeRelease ?? .noble,
                                       setupOption: setupOption,
                                       runningOption: model.desktopSetupAttempt?.option,
                                       run: model.runDesktopSetup)
                : nil,
            showDesktopLog: desktopLogAction,
            canShowDesktopLog: model.canShowDesktopLog,
            openSharing: model.sharingAvailable ? openSharing : nil,
            openDesktop: openDesktop
        )
        .onDisappear(perform: model.checkpoint)
    }
}

struct AccountRenameControls {
    let request: GuestAccountRename
    let canSubmit: Bool
    let usesRootShell: Bool
    let submit: () -> Void
    let cancel: () -> Void
}

struct DesktopSetupControls {
    let canRun: Bool
    let configured: Bool
    let release: GuestRelease
    let setupOption: DesktopSetupOption?
    let runningOption: DesktopSetupOption?
    let run: (DesktopSetupOption) -> Void

    var options: [DesktopSetupOption] {
        if let setupOption { return [setupOption] }
        guard configured, release.isUbuntu else { return release.desktopOptions }
        return release == .resolute ? [.gnome, .display, .store] : DesktopSetupOption.allCases
    }

    func title(for option: DesktopSetupOption) -> String {
        option == .gnome && !release.isUbuntu ? "GNOME" : option.title
    }

    var progressTitle: String? {
        guard let runningOption else { return nil }
        return runningOption == .gnome && !release.isUbuntu ? "Installing GNOME…" : runningOption.progressTitle
    }
}

struct TerminalSessionView: View {
    let text: String
    let running: Bool
    let send: (String) -> Void
    let paste: (String) -> Void
    let shutdown: () -> Void
    let forceStop: () -> Void
    var waitingForLoginPassword = false
    var diskResizeStatus: String? = nil
    var accountRename: AccountRenameControls? = nil
    var canChangeGuestPassword = false
    var desktopSetup: DesktopSetupControls? = nil
    var showDesktopLog: (() -> Void)? = nil
    var canShowDesktopLog = false
    var openSharing: (() -> Void)? = nil
    var openDesktop: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @AppStorage("ShowSessionStats") private var showSessionStats = false
    @State private var halfOpen = false
    @State private var keyboardOverride: InputMode?
    @State private var controlsExpanded = true
    @State private var inputScrollRequest = 0
    @State private var selectedConsoleText: String?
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
        .confirmationDialog("Force stop the guest?", isPresented: $confirmForceStop, titleVisibility: .visible) {
            Button("Force Stop", role: .destructive, action: forceStop)
        } message: {
            Text("The guest may lose unsaved work.")
        }
        .onChange(of: running) { _, active in
            if !active {
                keyboardOverride = nil
                selectedConsoleText = nil
            }
        }
        .onChange(of: waitingForLoginPassword, initial: true) { _, waiting in
            if waiting && keyboardOverride == nil { keyboardOverride = .deck }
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
        let textBottom = controlsClearance + 52 + (showSessionStats && running ? 30 : 0) + (overlaysConsole ? dockHeight : 0)
        let bannerHeight = accountRename.map { $0.request.submitted ? 72.0 : 126.0 }
            ?? (desktopSetup == nil && diskResizeStatus == nil ? 0 : 62)
        let textTop = max(safe.top, 16) + bannerHeight

        return ZStack(alignment: .bottomTrailing) {
            ConsoleView(
                text: text, showSystemKeyboard: mode == .system,
                inputScrollRequest: inputScrollRequest,
                insets: UIEdgeInsets(
                    top: textTop, left: max(safe.leading, 12),
                    bottom: textBottom,
                    right: max(safe.trailing, 12)
                ),
                send: typeInConsole,
                onSelectionChange: { selectedConsoleText = $0 }
            ) { folded in
                if halfOpen != folded {
                    keyboardOverride = nil
                    halfOpen = folded
                }
            }
            .frame(width: size.width, height: consoleHeight)
            .frame(maxHeight: .infinity, alignment: .top)

            Group {
                if let accountRename { accountRenameBanner(accountRename) }
                else if let desktopSetup { desktopSetupBanner(desktopSetup) }
                else if let diskResizeStatus {
                    Label(diskResizeStatus, systemImage: "internaldrive")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(.horizontal, 12)
                        .glassEffect(.regular.tint(.black.opacity(0.55)), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.top, max(safe.top, 10))
            .padding(.horizontal, max(12, safe.leading, safe.trailing))
            .frame(maxHeight: .infinity, alignment: .top)

            if mode == .deck {
                TerminalKeyboardDeck(height: heights.keys, keyAction: pressConsoleKey) {
                    clipboardButtons
                } useSystemKeyboard: {
                    keyboardOverride = .system
                }
                .padding(.leading, safe.leading)
                .padding(.trailing, safe.trailing)
                .frame(height: dockHeight, alignment: .top)
                .background(Color(white: 0.11).opacity(overlaysConsole ? 0.93 : 1))
            } else if mode == .system {
                TerminalShortcutBar(keyAction: pressConsoleKey) {
                    clipboardButtons
                } function: {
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

            VStack(alignment: .trailing, spacing: 4) {
                if showSessionStats && running { SessionStatsBadge() }
                floatingControls(mode: mode)
            }
            .padding(.trailing, max(safe.trailing, 12) + 4)
            .padding(.bottom, controlsBottom)
        }
    }

    private var clipboardButtons: some View {
        HStack(spacing: 5) {
            Button("Cut", systemImage: "scissors") {}
                .disabled(true)
            Button("Copy", systemImage: "doc.on.doc") {
                if let selectedConsoleText { UIPasteboard.general.string = selectedConsoleText }
            }
            .disabled(selectedConsoleText == nil)
            KeyboardPasteButton { text in
                inputScrollRequest &+= 1
                paste(text)
            }
        }
    }

    private func pressConsoleKey(_ key: TerminalKey, _ modifiers: TerminalModifiers) {
        if let text = key.text(for: modifiers) { typeInConsole(text) }
    }

    private func typeInConsole(_ input: String) {
        inputScrollRequest &+= 1
        send(input)
    }

    private func accountRenameBanner(_ rename: AccountRenameControls) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rename \(rename.request.old) to \(rename.request.new)")
                .font(.subheadline.weight(.semibold))
            Text(rename.request.submitted
                 ? rename.usesRootShell
                    ? "Save your work and sign out of the account being renamed. If you opened a root shell with su -, exit both shells."
                    : "Follow the console prompts. Save your work and sign out when asked."
                 : rename.usesRootShell
                    ? "Sign in as root, or sign in and run su - with your root password. Your account password and home folder carry over."
                    : "Sign in with an administrator account. Your password and home folder carry over.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !rename.request.submitted {
                HStack {
                    Button("Cancel", action: rename.cancel).buttonStyle(.glass)
                    Button("Rename Account", action: rename.submit)
                        .buttonStyle(.glassProminent)
                        .disabled(!rename.canSubmit)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 430)
        .glassEffect(.regular.tint(.black.opacity(0.65)), in: RoundedRectangle(cornerRadius: 14))
    }

    private func desktopSetupBanner(_ setup: DesktopSetupControls) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(setup.progressTitle ?? "Desktop setup")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if setup.runningOption == nil && !setup.canRun {
                    Text("Sign in to the guest to continue.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if setup.runningOption != nil {
                ProgressView()
            } else if let option = setup.setupOption {
                Button(setup.title(for: option)) { setup.run(option) }
                    .buttonStyle(.glassProminent)
                    .disabled(!setup.canRun)
            } else if let option = setup.options.first, setup.options.count == 1 {
                Button("Install \(setup.title(for: option))") { setup.run(option) }
                    .buttonStyle(.glassProminent)
                    .disabled(!setup.canRun)
            } else {
                Menu(setup.configured ? "Configure Desktop" : "Install Desktop") {
                    ForEach(setup.options, id: \.self) { option in
                        Button(setup.title(for: option)) { setup.run(option) }
                    }
                }
                    .buttonStyle(.glassProminent)
                    .disabled(!setup.canRun)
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
                    Toggle("Show RAM and Thermal Status", isOn: $showSessionStats)
                    if running {
                        Button("Follow Hinge Automatically", systemImage: "laptopcomputer") { keyboardOverride = nil }
                        Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { keyboardOverride = .hidden }
                        Button("iOS Keyboard", systemImage: "keyboard") { keyboardOverride = .system }
                        if waitingForLoginPassword {
                            Button("Use Different Username", systemImage: "person.crop.circle") {
                                // Clear any password input, then send EOF to return to the login prompt.
                                typeInConsole("\u{15}\u{04}")
                            }
                        }
                        Button("Change Guest Password", systemImage: "lock.rotation") {
                            if mode == .hidden { keyboardOverride = .deck }
                            typeInConsole("passwd\r")
                        }
                        .disabled(!canChangeGuestPassword)
                        if let openDesktop {
                            Button("Open Desktop", systemImage: "desktopcomputer", action: openDesktop)
                        }
                        if let showDesktopLog {
                            Button("Show Desktop Log", systemImage: "doc.text", action: showDesktopLog)
                                .disabled(!canShowDesktopLog)
                        }
                        if let openSharing {
                            Button("Files & Clipboard", systemImage: "arrow.left.arrow.right", action: openSharing)
                        }
                        if let desktopSetup {
                            Menu("Enter Setup Command", systemImage: "text.cursor") {
                                ForEach(desktopSetup.options, id: \.self) { option in
                                    Button(desktopSetup.title(for: option)) {
                                        typeInConsole(GuestDisk.desktopSetupCommand(for: option, release: desktopSetup.release))
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    Button("Hide Controls", systemImage: "rectangle.dashed") { controlsExpanded = false }
                    if running {
                        Divider()
                        Button("Shut Down Guest", systemImage: "power", action: shutdown)
                        Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                    }
                    Button("Back to Lintra", systemImage: "chevron.backward") { dismiss() }
                } label: {
                    controlIcon("ellipsis")
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Guest Options")
                .accessibilityIdentifier("terminal.session.options")
            } else {
                Button { controlsExpanded = true } label: { controlIcon("ellipsis") }
                    .accessibilityLabel("Show Guest Controls")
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
    let onSelectionChange: (String?) -> Void
    let onPostureChange: (Bool) -> Void

    func makeUIView(context: Context) -> ConsoleSurface { ConsoleSurface() }

    func updateUIView(_ view: ConsoleSurface, context: Context) {
        view.send = send
        view.onSelectionChange = onSelectionChange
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
    var onSelectionChange: ((String?) -> Void)?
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

    func textViewDidChangeSelection(_ textView: UITextView) {
        // Layout and transcript updates can also change the selection.
        Task { @MainActor [weak self] in
            guard let self, self.window != nil else { return }
            let selection = self.output.selectedTextRange.flatMap { range in
                range.isEmpty ? nil : self.output.text(in: range)
            }
            self.onSelectionChange?(selection)
        }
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
