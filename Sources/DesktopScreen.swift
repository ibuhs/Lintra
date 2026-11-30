// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import QuartzCore

struct DesktopScreen: View {
    let model: UbuntuModel
    let openConsole: () -> Void
    let openSetupConsole: () -> Void
    let openDisplayUpdate: () -> Void
    let openStoreSetup: () -> Void
    let openResizeSetup: () -> Void
    @AppStorage("ShowSessionStats") private var showSessionStats = false
    @AppStorage("FollowDeviceRotation") private var followDeviceRotation = true
    @Environment(\.dismiss) private var dismiss
    @State private var halfOpen = false
    @State private var keyboardOverride: Keyboard?
    @State private var zoomResetRequest = 0
    @State private var pointer = DesktopPointer()
    @State private var confirmForceStop = false
    @State private var desktopCommandTask: Task<Void, Never>?

    private enum Keyboard { case hidden, deck, system }

    private var showsBootDisplay: Bool {
        model.running && !model.desktopReady && model.activeRelease?.usesFirstBootWizard == true
    }

    var body: some View {
        GeometryReader { safeViewport in
            GeometryReader { viewport in
                let split = halfOpen && viewport.size.height > viewport.size.width
                let keyboard = model.running && (model.desktopReady || showsBootDisplay)
                    ? keyboardOverride ?? (split ? .deck : .hidden)
                    : .hidden
                let safe = safeViewport.safeAreaInsets
                let dockHeight = keyboard == .deck
                    ? (split ? (viewport.size.height / 2).rounded() : min(310, viewport.size.height * 0.62))
                    : 0

                let docked = keyboard == .deck && split
                let overlayHeight = keyboard == .deck && !docked ? dockHeight : 0
                let systemKeyboardHeight = keyboard == .system
                    ? max(0, viewport.size.height - safeViewport.size.height - safe.top)
                    : 0
                let controlsBottom = max(8, docked ? 8 : safe.bottom, overlayHeight + 8, systemKeyboardHeight + 8)
                let displayHeight = max(1, viewport.size.height - (docked ? dockHeight : 0))
                let automaticMode = followDeviceRotation && model.displayResizingConfigured &&
                    model.desktopReady && model.running
                    ? GuestDisplayMode(viewport: CGSize(width: viewport.size.width, height: displayHeight))
                    : nil

                VStack(spacing: 0) {
                    ZStack(alignment: .bottomTrailing) {
                        DesktopDisplay(systemKeyboard: keyboard == .system, zoomResetRequest: zoomResetRequest,
                                       pointer: pointer) { folded in
                            if halfOpen != folded {
                                halfOpen = folded
                                keyboardOverride = nil
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("desktop.display")
                        if !model.running || (!model.desktopReady && !showsBootDisplay) {
                            statusPanel
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        controls(keyboard: keyboard)
                            .padding(.trailing, max(16, safe.trailing + 8))
                            .padding(.bottom, controlsBottom)
                    }
                    .frame(height: displayHeight)
                    .overlay(alignment: .topTrailing) {
                        if showSessionStats && model.running {
                            SessionStatsBadge()
                                .padding(.top, max(12, safe.top))
                                .padding(.trailing, max(16, safe.trailing + 8))
                        }
                    }

                    if docked {
                        inputDeck(height: dockHeight, safe: safe, showsTrackpad: true)
                    }
                }
                .overlay(alignment: .bottom) {
                    if overlayHeight > 0 {
                        inputDeck(height: overlayHeight, safe: safe, showsTrackpad: false)
                    }
                }
                .task(id: automaticMode) {
                    do { try await Task.sleep(for: .milliseconds(300)) }
                    catch { return }
                    model.requestAutomaticDisplayMode(automaticMode)
                }
            }
            .ignoresSafeArea()
        }
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .confirmationDialog("Force stop the guest?", isPresented: $confirmForceStop, titleVisibility: .visible) {
            Button("Force Stop", role: .destructive, action: model.forceStop)
        } message: {
            Text("The guest may lose unsaved work.")
        }
        .onDisappear {
            desktopCommandTask?.cancel()
            model.checkpoint()
        }
    }

    private func inputDeck(height: CGFloat, safe: EdgeInsets, showsTrackpad: Bool) -> some View {
        let available = max(0, height - safe.bottom)
        let padHeight = showsTrackpad ? min(116, (available * 0.28).rounded()) : 0
        let keyboardHeight = max(0, available - (showsTrackpad ? padHeight + 12 : 0))
        return VStack(spacing: 0) {
            TerminalKeyboardDeck(height: keyboardHeight, keyAction: DesktopKeys.press) {
                keyboardOverride = .system
            }
            .frame(height: keyboardHeight, alignment: .top)

            if showsTrackpad {
                let shape = RoundedRectangle(cornerRadius: 18)
                DesktopTrackpad(pointer: pointer)
                    .frame(maxWidth: 350)
                    .frame(height: padHeight)
                    .background(.white.opacity(0.08), in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.14)).allowsHitTesting(false) }
                    .clipShape(shape)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, max(safe.leading, safe.trailing))
        .frame(height: height, alignment: .top)
        .background(Color(white: 0.11))
    }

    private var statusPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(Color(red: 1, green: 0.5, blue: 0.32))
                .accessibilityHidden(true)
            Text(model.running ? "\(model.activeRelease?.name ?? "Guest") Desktop" : "Guest is stopped")
                .font(.headline)
            if model.running {
                if let attempt = model.desktopSetupAttempt {
                    ProgressView(attempt.option == .gnome && !model.showsUbuntuDesktopOptions ? "Installing GNOME…" : attempt.option.progressTitle)
                } else if model.desktopConfigured {
                    ProgressView("Starting the graphical login…")
                } else {
                    Text(model.activeRelease == .freebsd
                         ? "Sign in as a FreeBSD administrator to install Xfce."
                         : "Sign in at the console to install the desktop.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if model.desktopSetupAttempt != nil || !model.desktopConfigured {
                    Button(model.desktopSetupAttempt == nil ? "Open Setup Console" : "Show Installation Log",
                           systemImage: "terminal", action: openSetupConsole)
                        .buttonStyle(.glass)
                } else {
                    Button("Open Console", systemImage: "terminal", action: openConsole)
                        .buttonStyle(.glass)
                }
            } else {
                Button("Back to Lintra", action: { dismiss() })
                    .buttonStyle(.glass)
            }
        }
        .padding(22)
        .frame(maxWidth: 310)
        .glassEffect(.regular.tint(.black.opacity(0.55)), in: RoundedRectangle(cornerRadius: 26))
        .padding(.horizontal, 18)
    }

    private func enterArmbianSetupCommand() {
        guard model.desktopBoot else { return }
        enterBootDisplayText(GuestDisk.desktopSetupCommand(for: .xfce, release: .armbian))
    }

    private func enterBootDisplayText(_ text: String) {
        guard desktopCommandTask == nil, showsBootDisplay else { return }
        desktopCommandTask = Task {
            defer { desktopCommandTask = nil }
            for character in text {
                guard !Task.isCancelled, model.running, let (usage, shifted) = DesktopKeys.ascii[character] else { return }
                DesktopKeys.tap(usage, modifiers: shifted ? .shift : [])
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    private func controls(keyboard: Keyboard) -> some View {
        HStack(spacing: 4) {
            if model.running && (model.desktopReady || showsBootDisplay) {
                Button {
                    keyboardOverride = keyboard == .hidden ? .deck : .hidden
                } label: {
                    icon(keyboard == .hidden ? "keyboard" : "keyboard.chevron.compact.down")
                }
                .accessibilityLabel(keyboard == .hidden ? "Show Keyboard" : "Hide Keyboard")
            }
            Menu {
                Toggle("Show RAM and Thermal Status", isOn: $showSessionStats)
                if model.running && (model.desktopReady || showsBootDisplay) {
                    Button("Reset Zoom", systemImage: "minus.magnifyingglass") { zoomResetRequest &+= 1 }
                }
                if showsBootDisplay {
                    if let release = model.activeRelease, let username = model.username(for: release) {
                        Button("Enter Saved Username", systemImage: "person.crop.circle") {
                            enterBootDisplayText(username + "\r")
                        }
                        .disabled(desktopCommandTask != nil)
                    }
                    if model.desktopBoot {
                        Button("Enter Xfce Setup Command", systemImage: "text.cursor", action: enterArmbianSetupCommand)
                            .disabled(desktopCommandTask != nil)
                    }
                    Button("iOS Keyboard", systemImage: "keyboard") { keyboardOverride = .system }
                } else {
                    Button("Open Console", systemImage: "terminal", action: openConsole)
                }
                if model.running && model.needsDisplayModesUpdate {
                    Button("Update Display Modes", systemImage: "display", action: openDisplayUpdate)
                }
                if model.running && model.desktopReady {
                    if model.showsUbuntuDesktopOptions {
                        if model.displayResizingConfigured {
                            Toggle("Follow Device Rotation", isOn: $followDeviceRotation)
                        } else {
                            Button("Set Up Display Resizing", systemImage: "arrow.trianglehead.clockwise.rotate.90",
                                   action: openResizeSetup)
                        }
                        Button("Install App Store", systemImage: "bag", action: openStoreSetup)
                    }
                    Button("Desktop Setup", systemImage: "gearshape", action: openSetupConsole)
                    Button("iOS Keyboard", systemImage: "keyboard") { keyboardOverride = .system }
                    Button("Follow Hinge Automatically", systemImage: "laptopcomputer") { keyboardOverride = nil }
                }
                if model.running {
                    Divider()
                    Button("Shut Down Guest", systemImage: "power", action: model.shutdown)
                    Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                }
                Button("Back to Lintra", systemImage: "chevron.backward") { dismiss() }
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
    let zoomResetRequest: Int
    let pointer: DesktopPointer
    let onHingeChange: (Bool) -> Void

    func makeUIView(context: Context) -> DesktopSurface { DesktopSurface(pointer: pointer) }

    func updateUIView(_ view: DesktopSurface, context: Context) {
        view.onHingeChange = onHingeChange
        view.setSystemKeyboardVisible(systemKeyboard)
        view.zoomResetRequest = zoomResetRequest
    }
}

private final class DesktopSurface: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    private let metalLayer = CAMetalLayer()
    private let pointer: DesktopPointer
    private var keyboardVisible = false
    private var hardwareKeys = Set<UInt8>()
    private var dragging = false
    private var zoom = DesktopZoom()
    private var directDrag = false
    private var pansDisplay = false
    private var zoomedHoldStart: CGPoint?
    private lazy var pinchRecognizer = UIPinchGestureRecognizer(target: self, action: #selector(pinchDisplay(_:)))
    private lazy var dragRecognizer = UIPanGestureRecognizer(target: self, action: #selector(dragPointer(_:)))
    var onHingeChange: ((Bool) -> Void)?
    var zoomResetRequest = 0 {
        didSet {
            guard zoomResetRequest != oldValue else { return }
            zoom = DesktopZoom()
            applyZoom()
        }
    }

    override var canBecomeFirstResponder: Bool { keyboardVisible }
    var hasText: Bool { true }
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no

    init(pointer: DesktopPointer) {
        self.pointer = pointer
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Guest desktop display"
        layer.addSublayer(metalLayer)

        pinchRecognizer.delegate = self
        pinchRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(pinchRecognizer)
        dragRecognizer.maximumNumberOfTouches = 1
        dragRecognizer.delegate = self
        addGestureRecognizer(dragRecognizer)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapPointer(_:)))
        tap.require(toFail: dragRecognizer)
        addGestureRecognizer(tap)
        let secondary = UITapGestureRecognizer(target: self, action: #selector(tapPointer(_:)))
        secondary.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        secondary.buttonMaskRequired = .secondary
        addGestureRecognizer(secondary)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(rightClick(_:))))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrollWheel(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        scroll.delegate = self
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
            pointer.onTrackpadMove = nil
            ubuntu_set_display_layer(nil)
        } else {
            ubuntu_set_display_layer(Unmanaged.passUnretained(metalLayer).toOpaque())
            pointer.onTrackpadMove = { [weak self] point in
                guard let self, self.zoom.isMagnified, !self.isPinching else { return }
                self.zoom.follow(point)
                self.applyZoom()
            }
            updateResponder()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        applyZoom()
    }

    private func applyZoom() {
        let picture = zoom.picture(in: bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Keep the drawable at viewport resolution while magnifying its presentation.
        metalLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        metalLayer.position = CGPoint(x: picture.midX, y: picture.midY)
        metalLayer.setAffineTransform(CGAffineTransform(scaleX: zoom.scale, y: zoom.scale))
        CATransaction.commit()
    }

    private var isPinching: Bool { pinchRecognizer.state == .began || pinchRecognizer.state == .changed }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if recognizer === dragRecognizer { directDrag = touch.type == .direct }
        return true
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        (recognizer === pinchRecognizer && other is UIPanGestureRecognizer) ||
            (other === pinchRecognizer && recognizer is UIPanGestureRecognizer)
    }

    @objc private func pinchDisplay(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            endDrag()
            zoomedHoldStart = nil
            zoom.magnify(by: gesture.scale, at: gesture.location(in: self), in: bounds)
            gesture.scale = 1
        case .ended, .cancelled:
            if zoom.scale < 1.05 { zoom = DesktopZoom() }
        default:
            return
        }
        applyZoom()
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
        endDrag()
    }

    private func position(_ point: CGPoint, clamp: Bool = false) -> CGPoint? {
        guard ubuntu_display_size(nil, nil), !bounds.isEmpty, clamp || bounds.contains(point) else { return nil }
        return zoom.normalized(point, in: bounds)
    }

    private func endDrag() {
        dragging = false
        pointer.setDragging(false, from: .display)
    }

    @objc private func tapPointer(_ gesture: UITapGestureRecognizer) {
        guard let point = position(gesture.location(in: self)) else { return }
        pointer.click(gesture.buttonMaskRequired == .secondary ? .right : .left, at: point)
    }

    @objc private func dragPointer(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { pansDisplay = directDrag && zoom.isMagnified }
        if isPinching {
            gesture.setTranslation(.zero, in: self)
            return
        }
        if pansDisplay, gesture.state == .began || gesture.state == .changed {
            zoom.pan(by: gesture.translation(in: self), in: bounds)
            gesture.setTranslation(.zero, in: self)
            applyZoom()
            return
        }
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            guard let start = position(CGPoint(x: location.x - translation.x, y: location.y - translation.y)) else { return }
            dragging = true
            pointer.move(to: start)
            pointer.setDragging(true, from: .display)
        case .changed:
            guard dragging, let next = position(location, clamp: true) else { return }
            pointer.move(to: next)
        case .ended, .cancelled, .failed:
            pansDisplay = false
            endDrag()
        default:
            break
        }
    }

    @objc private func rightClick(_ gesture: UILongPressGestureRecognizer) {
        guard !isPinching else { return }
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard let point = position(location) else { return }
            if zoom.isMagnified {
                zoomedHoldStart = location
                pointer.move(to: point)
            } else {
                pointer.click(.right, at: point)
            }
        case .changed:
            guard let start = zoomedHoldStart, let next = position(location, clamp: true) else { return }
            if !dragging {
                guard hypot(location.x - start.x, location.y - start.y) > 8,
                      let initial = position(start) else { return }
                pointer.move(to: initial)
                pointer.setDragging(true, from: .display)
                dragging = true
            }
            pointer.move(to: next)
        case .ended, .cancelled, .failed:
            if let start = zoomedHoldStart {
                if gesture.state == .ended, !dragging, let point = position(start) {
                    pointer.click(.right, at: point)
                }
                zoomedHoldStart = nil
                endDrag()
            }
        default:
            break
        }
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed,
              let point = position(gesture.location(in: self)) else { return }
        pointer.move(to: point)
    }

    @objc private func scrollWheel(_ gesture: UIPanGestureRecognizer) {
        if isPinching {
            gesture.setTranslation(.zero, in: self)
            return
        }
        guard gesture.state == .changed else { return }
        let steps = gesture.translation(in: self).y / 24
        guard abs(steps) >= 1 else { return }
        pointer.scroll(Int8(max(-127, min(127, steps))), at: position(gesture.location(in: self)))
        gesture.setTranslation(.zero, in: self)
    }
}

// Uses the same viewport-based zoom as Windows iOS. Lintra always fills its canvas.
private struct DesktopZoom {
    private(set) var scale: CGFloat = 1
    private var origin = CGPoint.zero

    var isMagnified: Bool { scale > 1.001 }

    func picture(in bounds: CGRect) -> CGRect {
        let width = bounds.width * scale
        let height = bounds.height * scale
        return CGRect(x: bounds.minX - origin.x * width, y: bounds.minY - origin.y * height,
                      width: width, height: height)
    }

    func normalized(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        let picture = picture(in: bounds)
        return CGPoint(x: min(1, max(0, (point.x - picture.minX) / picture.width)),
                       y: min(1, max(0, (point.y - picture.minY) / picture.height)))
    }

    mutating func magnify(by factor: CGFloat, at point: CGPoint, in bounds: CGRect) {
        guard factor.isFinite, factor > 0, !bounds.isEmpty else { return }
        let anchor = normalized(point, in: bounds)
        scale = min(4, max(1, scale * factor))
        setOrigin(x: anchor.x - (point.x - bounds.minX) / (bounds.width * scale),
                  y: anchor.y - (point.y - bounds.minY) / (bounds.height * scale))
    }

    mutating func pan(by delta: CGPoint, in bounds: CGRect) {
        guard !bounds.isEmpty else { return }
        setOrigin(x: origin.x - delta.x / (bounds.width * scale),
                  y: origin.y - delta.y / (bounds.height * scale))
    }

    mutating func follow(_ point: CGPoint) {
        let limit = 1 - 1 / scale
        setOrigin(x: point.x * limit, y: point.y * limit)
    }

    private mutating func setOrigin(x: CGFloat, y: CGFloat) {
        let limit = 1 - 1 / scale
        origin = CGPoint(x: min(max(x, 0), limit), y: min(max(y, 0), limit))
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
