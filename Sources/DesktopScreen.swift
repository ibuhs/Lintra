// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import QuartzCore

struct DesktopScreen: View {
    let model: UbuntuModel
    let openConsole: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var halfOpen = false
    @State private var keyboardOverride: Keyboard?
    @State private var confirmForceStop = false

    private enum Keyboard { case hidden, deck, system }

    var body: some View {
        GeometryReader { safeViewport in
            GeometryReader { viewport in
                let split = halfOpen && viewport.size.height > viewport.size.width
                let keyboard = model.desktopReady && model.running
                    ? keyboardOverride ?? (split ? .deck : .hidden)
                    : .hidden
                let safe = safeViewport.safeAreaInsets
                let dockHeight = keyboard == .deck
                    ? (split ? (viewport.size.height / 2).rounded() : min(310, viewport.size.height * 0.62))
                    : 0

                VStack(spacing: 0) {
                    ZStack(alignment: .bottomTrailing) {
                        DesktopDisplay(systemKeyboard: keyboard == .system) { folded in
                            if halfOpen != folded {
                                halfOpen = folded
                                keyboardOverride = nil
                            }
                        }
                        if !model.desktopReady || !model.running {
                            statusPanel
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        controls(keyboard: keyboard)
                            .padding(.trailing, max(16, safe.trailing + 8))
                            .padding(.bottom, max(8, dockHeight > 0 ? 8 : safe.bottom))
                    }
                    .frame(height: max(1, viewport.size.height - dockHeight))

                    if keyboard == .deck {
                        TerminalKeyboardDeck(
                            height: max(0, dockHeight - safe.bottom),
                            keyAction: DesktopKeys.press
                        ) {
                            keyboardOverride = .system
                        } hideKeyboard: {
                            keyboardOverride = .hidden
                        }
                        .padding(.horizontal, max(safe.leading, safe.trailing))
                        .frame(height: dockHeight, alignment: .top)
                        .background(Color(white: 0.11))
                    }
                }
            }
            .ignoresSafeArea(.container)
        }
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .confirmationDialog("Force stop Ubuntu?", isPresented: $confirmForceStop, titleVisibility: .visible) {
            Button("Force Stop", role: .destructive, action: model.forceStop)
        } message: {
            Text("Ubuntu may lose unsaved work.")
        }
        .onDisappear(perform: model.checkpoint)
    }

    private var statusPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(Color(red: 1, green: 0.5, blue: 0.32))
                .accessibilityHidden(true)
            Text(model.running ? "Ubuntu Desktop" : "Ubuntu is stopped")
                .font(.headline)
            if model.running {
                if model.desktopSetupAttempt != nil {
                    ProgressView("Installing Xfce…")
                } else if model.desktopConfigured {
                    ProgressView("Starting the graphical login…")
                } else {
                    Text("First launch? Install Xfce from the Ubuntu console.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button(model.desktopSetupAttempt != nil ? "Show Installation Log" : model.desktopConfigured ? "Open Console" : "Open Setup Console",
                       systemImage: "terminal", action: openConsole)
                    .buttonStyle(.glass)
            } else {
                Button("Back to Ubuntu iOS", action: { dismiss() })
                    .buttonStyle(.glass)
            }
        }
        .padding(22)
        .frame(maxWidth: 310)
        .glassEffect(.regular.tint(.black.opacity(0.55)), in: RoundedRectangle(cornerRadius: 26))
        .padding(.horizontal, 18)
    }

    private func controls(keyboard: Keyboard) -> some View {
        HStack(spacing: 4) {
            if model.desktopReady && model.running {
                Button {
                    keyboardOverride = keyboard == .hidden ? .deck : .hidden
                } label: {
                    icon(keyboard == .hidden ? "keyboard" : "keyboard.chevron.compact.down")
                }
                .accessibilityLabel(keyboard == .hidden ? "Show Keyboard" : "Hide Keyboard")
            }
            Menu {
                Button("Open Console", systemImage: "terminal", action: openConsole)
                if model.running && model.desktopReady {
                    Button("iOS Keyboard", systemImage: "keyboard") { keyboardOverride = .system }
                    Button("Follow Hinge Automatically", systemImage: "laptopcomputer") { keyboardOverride = nil }
                }
                if model.running {
                    Divider()
                    Button("Shut Down Ubuntu", systemImage: "power", action: model.shutdown)
                    Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                }
                Button("Back to Ubuntu iOS", systemImage: "chevron.backward") { dismiss() }
            } label: {
                icon("ellipsis")
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Desktop Options")
        }
        .buttonStyle(.plain)
        .padding(2)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.13)) }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

private struct DesktopDisplay: UIViewRepresentable {
    let systemKeyboard: Bool
    let onHingeChange: (Bool) -> Void

    func makeUIView(context: Context) -> DesktopSurface { DesktopSurface() }

    func updateUIView(_ view: DesktopSurface, context: Context) {
        view.onHingeChange = onHingeChange
        view.setSystemKeyboardVisible(systemKeyboard)
    }
}

private final class DesktopSurface: UIView, UIKeyInput {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var keyboardVisible = false
    private var hardwareKeys = Set<UInt8>()
    private var lastPointer = CGPoint(x: 0.5, y: 0.5)
    private var buttons: UInt8 = 0
    var onHingeChange: ((Bool) -> Void)?

    override var canBecomeFirstResponder: Bool { keyboardVisible }
    var hasText: Bool { true }
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isAccessibilityElement = true
        accessibilityLabel = "Ubuntu desktop display"

        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragPointer(_:)))
        drag.maximumNumberOfTouches = 1
        addGestureRecognizer(drag)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapPointer(_:)))
        tap.require(toFail: drag)
        addGestureRecognizer(tap)
        let secondary = UITapGestureRecognizer(target: self, action: #selector(tapPointer(_:)))
        secondary.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        secondary.buttonMaskRequired = .secondary
        addGestureRecognizer(secondary)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(rightClick(_:))))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrollWheel(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.allowedScrollTypesMask = .all
        addGestureRecognizer(scroll)

        if #available(iOS 27.1, *) {
            addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.onHingeChange?(update.hinge?.status == .partiallyOpen)
            })
        }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            releaseInput()
            ubuntu_set_display_layer(nil)
        } else {
            ubuntu_set_display_layer(Unmanaged.passUnretained(layer).toOpaque())
            updateResponder()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        let metal = layer as! CAMetalLayer
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }

    func setSystemKeyboardVisible(_ visible: Bool) {
        guard keyboardVisible != visible else { return }
        keyboardVisible = visible
        if !visible { releaseInput() }
        updateResponder()
    }

    private func updateResponder() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            if self.keyboardVisible && !self.isFirstResponder { self.becomeFirstResponder() }
            if !self.keyboardVisible && self.isFirstResponder { self.resignFirstResponder() }
        }
    }

    func insertText(_ text: String) {
        for scalar in text.unicodeScalars {
            if let (key, shifted) = DesktopKeys.ascii[Character(scalar)] {
                DesktopKeys.tap(key, modifiers: shifted ? .shift : [])
            } else if !scalar.isASCII {
                // GTK's Unicode entry also works in the graphical login field.
                DesktopKeys.tap(24, modifiers: [.control, .shift])
                for digit in String(scalar.value, radix: 16) {
                    if let (key, _) = DesktopKeys.ascii[digit] { DesktopKeys.tap(key, modifiers: []) }
                }
                DesktopKeys.tap(40, modifiers: [])
            }
        }
    }

    func deleteBackward() { DesktopKeys.press(.backspace, []) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = presses
        for press in presses {
            guard let usage = press.key.flatMap({ UInt8(exactly: $0.keyCode.rawValue) }) else { continue }
            hardwareKeys.insert(usage)
            ubuntu_desktop_key(usage, true)
            unhandled.remove(press)
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = release(presses)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = release(presses)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    private func release(_ presses: Set<UIPress>) -> Set<UIPress> {
        var unhandled = presses
        for press in presses {
            guard let usage = press.key.flatMap({ UInt8(exactly: $0.keyCode.rawValue) }),
                  hardwareKeys.remove(usage) != nil else { continue }
            ubuntu_desktop_key(usage, false)
            unhandled.remove(press)
        }
        return unhandled
    }

    private func releaseInput() {
        for usage in hardwareKeys { ubuntu_desktop_key(usage, false) }
        hardwareKeys.removeAll()
        if buttons != 0 {
            buttons = 0
            sendPointer()
        }
    }

    private func position(_ point: CGPoint, clamp: Bool = false) -> CGPoint? {
        var width: UInt32 = 0
        var height: UInt32 = 0
        guard ubuntu_display_size(&width, &height), width > 0, height > 0, !bounds.isEmpty else { return nil }
        let ratio = min(bounds.width / CGFloat(width), bounds.height / CGFloat(height))
        let size = CGSize(width: CGFloat(width) * ratio, height: CGFloat(height) * ratio)
        let x = (point.x - (bounds.width - size.width) / 2) / size.width
        let y = (point.y - (bounds.height - size.height) / 2) / size.height
        guard clamp || ((0...1).contains(x) && (0...1).contains(y)) else { return nil }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    private func sendPointer(wheel: Int8 = 0) {
        ubuntu_desktop_pointer(lastPointer.x, lastPointer.y, buttons, wheel)
    }

    @objc private func tapPointer(_ gesture: UITapGestureRecognizer) {
        guard let point = position(gesture.location(in: self)) else { return }
        lastPointer = point
        buttons = gesture.buttonMaskRequired == .secondary ? 2 : 1
        sendPointer()
        buttons = 0
        sendPointer()
    }

    @objc private func dragPointer(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            guard let start = position(CGPoint(x: location.x - translation.x, y: location.y - translation.y)) else { return }
            lastPointer = start
            buttons = 1
            sendPointer()
        case .changed:
            guard buttons == 1, let next = position(location, clamp: true) else { return }
            lastPointer = next
            sendPointer()
        case .ended, .cancelled, .failed:
            if buttons == 1 {
                buttons = 0
                sendPointer()
            }
        default:
            break
        }
    }

    @objc private func rightClick(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let point = position(gesture.location(in: self)) else { return }
        lastPointer = point
        buttons = 2
        sendPointer()
        buttons = 0
        sendPointer()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed,
              let point = position(gesture.location(in: self)) else { return }
        lastPointer = point
        sendPointer()
    }

    @objc private func scrollWheel(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .changed else { return }
        let steps = gesture.translation(in: self).y / 24
        guard abs(steps) >= 1 else { return }
        if let point = position(gesture.location(in: self)) { lastPointer = point }
        sendPointer(wheel: Int8(max(-127, min(127, steps))))
        gesture.setTranslation(.zero, in: self)
    }
}

private enum DesktopKeys {
    static let ascii: [Character: (UInt8, Bool)] = {
        var keys = [Character: (UInt8, Bool)]()
        let rows: [(UInt8, String, String)] = [
            (4, "abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ"),
            (30, "1234567890", "!@#$%^&*()"),
            (44, " -=[]\\", " _+{}|"),
            (51, ";'`,./", ":\"~<>?"),
        ]
        for (start, lower, upper) in rows {
            for (index, pair) in zip(lower, upper).enumerated() {
                let usage = start + UInt8(index)
                keys[pair.0] = (usage, false)
                if pair.0 != pair.1 { keys[pair.1] = (usage, true) }
            }
        }
        keys["\r"] = (40, false)
        keys["\n"] = (40, false)
        keys["\t"] = (43, false)
        return keys
    }()

    static func press(_ key: TerminalKey, _ modifiers: TerminalModifiers) {
        var modifiers = modifiers
        let usage: UInt8
        switch key {
        case let .character(base, shifted):
            guard base.count == 1, let character = base.first, let value = ascii[character] else { return }
            if modifiers.contains(.capsLock), base != shifted && base.uppercased() == shifted {
                modifiers.formSymmetricDifference(.shift)
            }
            usage = value.0
        case .enter: usage = 40
        case .escape: usage = 41
        case .backspace: usage = 42
        case .tab: usage = 43
        case .home: usage = 74
        case .pageUp: usage = 75
        case .delete: usage = 76
        case .end: usage = 77
        case .pageDown: usage = 78
        case .right: usage = 79
        case .left: usage = 80
        case .down: usage = 81
        case .up: usage = 82
        case let .function(number):
            guard (1...12).contains(number) else { return }
            usage = 57 + UInt8(number)
        case .modifier:
            return
        }
        tap(usage, modifiers: modifiers)
    }

    static func tap(_ usage: UInt8, modifiers: TerminalModifiers) {
        let order: [(TerminalModifiers, UInt8)] = [(.control, 0xe0), (.shift, 0xe1), (.alt, 0xe2)]
        let held = order.filter { modifiers.contains($0.0) }
        for (_, code) in held { ubuntu_desktop_key(code, true) }
        ubuntu_desktop_key(usage, true)
        ubuntu_desktop_key(usage, false)
        for (_, code) in held.reversed() { ubuntu_desktop_key(code, false) }
    }
}
