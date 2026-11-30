// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

@MainActor
final class DesktopPointer {
    enum Button: UInt8 { case left = 1, right = 2 }
    enum Surface { case display, trackpad }

    private var position = CGPoint(x: 0.5, y: 0.5)
    private var dragSurfaces: Set<Surface> = []
    var onTrackpadMove: ((CGPoint) -> Void)?

    private var buttons: UInt8 { dragSurfaces.isEmpty ? 0 : Button.left.rawValue }

    func move(to point: CGPoint) {
        position = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        send(buttons: buttons)
    }

    func move(by delta: CGPoint, padWidth: CGFloat) {
        let width = max(220, padWidth)
        let gain = min(2.2, 0.95 + hypot(delta.x, delta.y) * 0.05)
        move(to: CGPoint(
            x: position.x + delta.x * gain / width,
            y: position.y + delta.y * gain / (width * 0.75)
        ))
        onTrackpadMove?(position)
    }

    func click(_ button: Button, at point: CGPoint? = nil) {
        if let point { position = point }
        send(buttons: buttons | button.rawValue)
        send(buttons: buttons)
    }

    func scroll(_ steps: Int8, at point: CGPoint? = nil) {
        if let point { position = point }
        send(buttons: buttons, wheel: steps)
    }

    func setDragging(_ active: Bool, from surface: Surface) {
        let previous = buttons
        if active { dragSurfaces.insert(surface) }
        else { dragSurfaces.remove(surface) }
        if buttons != previous { send(buttons: buttons) }
    }

    private func send(buttons: UInt8, wheel: Int8 = 0) {
        ubuntu_desktop_pointer(position.x, position.y, buttons, wheel)
    }
}

struct DesktopTrackpad: UIViewRepresentable {
    let pointer: DesktopPointer

    func makeUIView(context: Context) -> DesktopTrackpadSurface { DesktopTrackpadSurface(pointer: pointer) }
    func updateUIView(_ view: DesktopTrackpadSurface, context: Context) {}

    static func dismantleUIView(_ view: DesktopTrackpadSurface, coordinator: Void) {
        view.endDrag()
    }
}

final class DesktopTrackpadSurface: UIView {
    private let pointer: DesktopPointer
    private let haptics = UIImpactFeedbackGenerator(style: .light)
    private var lastTap: CFTimeInterval?

    init(pointer: DesktopPointer) {
        self.pointer = pointer
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Ubuntu desktop trackpad"
        accessibilityIdentifier = "desktop.trackpad"
        accessibilityHint = "Slide to move the pointer. Tap to click. Use two fingers to scroll or right-click."
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Right Click") { [weak self] _ in
                guard let self else { return false }
                self.rightClickPointer()
                return true
            }
        ]

        let move = UIPanGestureRecognizer(target: self, action: #selector(movePointer(_:)))
        move.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrollPointer(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2

        let tap = UITapGestureRecognizer(target: self, action: #selector(clickPointer))
        let rightTap = UITapGestureRecognizer(target: self, action: #selector(rightClickPointer))
        rightTap.numberOfTouchesRequired = 2
        tap.require(toFail: move)
        tap.require(toFail: rightTap)
        rightTap.require(toFail: scroll)

        for gesture in [move, scroll, tap, rightTap] { addGestureRecognizer(gesture) }
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { endDrag() }
    }

    override func accessibilityActivate() -> Bool {
        clickPointer()
        return true
    }

    @objc private func clickPointer() {
        lastTap = CACurrentMediaTime()
        haptics.impactOccurred()
        pointer.click(.left)
    }

    @objc private func rightClickPointer() {
        lastTap = nil
        haptics.impactOccurred()
        pointer.click(.right)
    }

    @objc private func movePointer(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            if gesture.state == .began {
                if let lastTap, CACurrentMediaTime() - lastTap < 0.32 {
                    pointer.setDragging(true, from: .trackpad)
                }
                lastTap = nil
            }
            pointer.move(by: gesture.translation(in: self), padWidth: bounds.width)
            gesture.setTranslation(.zero, in: self)
        case .ended, .cancelled, .failed:
            endDrag()
        default:
            break
        }
    }

    @objc private func scrollPointer(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        lastTap = nil
        let translation = gesture.translation(in: self)
        let steps = Int8(clamping: Int(translation.y / 16))
        guard steps != 0 else { return }
        pointer.scroll(steps)
        gesture.setTranslation(CGPoint(x: 0, y: translation.y - CGFloat(steps) * 16), in: self)
    }

    func endDrag() {
        lastTap = nil
        pointer.setDragging(false, from: .trackpad)
    }
}
