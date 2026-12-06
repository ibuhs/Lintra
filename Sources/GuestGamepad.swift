// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import GameController

@MainActor
final class GuestGamepad: NSObject {
    private var active = false
    private var controller: GCController?
    private var controllerGeneration = 0
    private var lastState = State()

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active

        if active {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(controllersChanged),
                               name: .GCControllerDidConnect, object: nil)
            center.addObserver(self, selector: #selector(controllersChanged),
                               name: .GCControllerDidDisconnect, object: nil)
            updateController()
        } else {
            let center = NotificationCenter.default
            center.removeObserver(self, name: .GCControllerDidConnect, object: nil)
            center.removeObserver(self, name: .GCControllerDidDisconnect, object: nil)
            selectController(nil)
        }
    }

    @objc nonisolated private func controllersChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.updateController() }
    }

    private func updateController() {
        guard active else { return }
        let controllers = GCController.controllers()
        if let controller, controllers.contains(where: { $0 === controller }) { return }
        selectController(controllers.first { !$0.isSnapshot && $0.extendedGamepad != nil })
    }

    private func selectController(_ next: GCController?) {
        controller?.extendedGamepad?.valueChangedHandler = nil
        controllerGeneration &+= 1
        lastState = State()
        ubuntu_gamepad_reset()
        controller = next
        guard let next, let gamepad = next.extendedGamepad else { return }

        next.handlerQueue = .main
        let generation = controllerGeneration
        gamepad.valueChangedHandler = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.controllerGeneration == generation,
                      let gamepad = self.controller?.extendedGamepad else { return }
                self.publish(State(gamepad))
            }
        }
        publish(State(gamepad))
    }

    private func publish(_ state: State) {
        guard state != lastState else { return }
        lastState = state
        ubuntu_gamepad_state(state.buttons, state.leftX, state.leftY, state.rightX, state.rightY,
                             state.leftTrigger, state.rightTrigger, state.hatX, state.hatY)
    }

    private struct State: Equatable {
        var buttons: UInt32 = 0
        var leftX: Int16 = 0
        var leftY: Int16 = 0
        var rightX: Int16 = 0
        var rightY: Int16 = 0
        var leftTrigger: UInt8 = 0
        var rightTrigger: UInt8 = 0
        var hatX: Int8 = 0
        var hatY: Int8 = 0

        init() {}

        init(_ gamepad: GCExtendedGamepad) {
            // In native button-mask order.
            let inputs: [GCControllerButtonInput?] = [
                gamepad.buttonA, gamepad.buttonB, gamepad.buttonX, gamepad.buttonY,
                gamepad.leftShoulder, gamepad.rightShoulder, gamepad.buttonOptions,
                gamepad.buttonMenu, gamepad.buttonHome, gamepad.leftThumbstickButton,
                gamepad.rightThumbstickButton
            ]
            for (bit, button) in inputs.enumerated() where button?.isPressed == true {
                buttons |= UInt32(1) << bit
            }

            leftX = Self.stick(gamepad.leftThumbstick.xAxis.value)
            leftY = Self.stick(-gamepad.leftThumbstick.yAxis.value)
            rightX = Self.stick(gamepad.rightThumbstick.xAxis.value)
            rightY = Self.stick(-gamepad.rightThumbstick.yAxis.value)
            leftTrigger = Self.trigger(gamepad.leftTrigger.value)
            rightTrigger = Self.trigger(gamepad.rightTrigger.value)
            hatX = Self.direction(positive: gamepad.dpad.right, negative: gamepad.dpad.left)
            hatY = Self.direction(positive: gamepad.dpad.down, negative: gamepad.dpad.up)
        }

        private static func stick(_ value: Float) -> Int16 {
            guard value.isFinite else { return 0 }
            return Int16((max(-1, min(1, value)) * 32767).rounded())
        }

        private static func trigger(_ value: Float) -> UInt8 {
            guard value.isFinite else { return 0 }
            return UInt8((max(0, min(1, value)) * 255).rounded())
        }

        private static func direction(positive: GCControllerButtonInput, negative: GCControllerButtonInput) -> Int8 {
            Int8(positive.isPressed ? 1 : 0) - Int8(negative.isPressed ? 1 : 0)
        }
    }
}
