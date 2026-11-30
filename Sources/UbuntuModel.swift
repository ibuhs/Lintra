// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Observation
import UIKit

struct DesktopSetupAttempt: Equatable {
    let id: UUID
    let environment: DesktopEnvironment
}

@MainActor @Observable
final class UbuntuModel {
    private(set) var installed = GuestDisk.isInstalled
    private(set) var hasPairing = FileManager.default.fileExists(atPath: GuestDisk.pairing.path)
    private(set) var jitReady = false
    private(set) var running = false
    private(set) var activity: String?
    private(set) var console = ""
    private(set) var desktopBoot = false
    private(set) var desktopReady = false
    private(set) var desktopConfigured = UserDefaults.standard.bool(forKey: "DesktopConfigured")
    private(set) var desktopSetupAttempt: DesktopSetupAttempt?
    var error: String?
    private var diskTask: Task<Void, Never>?
    private var jitTask: Task<Void, Never>?
    private var terminal = ConsoleBuffer()
    private var observing = false
    private var triedSavedPairing = false

    #if !targetEnvironment(simulator)
    private var hasXcodeDebugger: Bool {
        ProcessInfo.processInfo.environment["UBUNTUIOS_XCODE_RUN"] == "1" && ubuntu_debugger_attached()
    }
    #endif

    var busy: Bool {
        #if targetEnvironment(simulator)
        return diskTask != nil || jitTask != nil
        #else
        return diskTask != nil || jitTask != nil || LocalDevicePairing.shared.isRunning
        #endif
    }
    var canStart: Bool { installed && jitReady && !running && !busy }
    var installing: Bool { diskTask != nil }
    var canRunDesktopSetup: Bool {
        guard running, desktopBoot, desktopSetupAttempt == nil,
              let line = console.split(separator: "\n", omittingEmptySubsequences: false).last else { return false }
        return line.hasSuffix("$ ") || line.hasSuffix("# ")
    }

    private static let trapGuard: Void = ubuntu_install_jit_guard()
    private static func installTrapGuardIfNeeded() { _ = trapGuard }

    func observeVM() async {
        guard !observing else { return }
        observing = true
        defer { observing = false }
        Self.installTrapGuardIfNeeded()
        while !Task.isCancelled {
            jitReady = ubuntu_jit_available()
            if let data = readConsole(), !data.isEmpty {
                let result = terminal.append(data)
                console = result.text
                if desktopBoot { observeDesktopStatus() }
                if result.needsCursorReply {
                    send("\u{1B}[1;\(result.column)R")
                }
            }
            let live = ubuntu_is_running()
            if running && !live {
                desktopSetupAttempt = nil
                let reason = ubuntu_exit_reason()
                if reason != 0 { error = "Ubuntu stopped unexpectedly. VM exit code \(reason)." }
            }
            running = live
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    func install(password: String) {
        guard !installed, !busy else { return }
        activity = "Downloading Ubuntu from Canonical…"
        diskTask = Task {
            defer { diskTask = nil; activity = nil }
            do {
                try await GuestDisk.install(password: password) { status in
                    self.activity = status
                }
                installed = GuestDisk.isInstalled
                if installed { setDesktopConfigured(false) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancelInstall() {
        diskTask?.cancel()
        if diskTask != nil { activity = "Cancelling…" }
    }

    func importDisk(_ url: URL) {
        guard !installed, !busy else { return }
        activity = "Importing the Ubuntu disk…"
        diskTask = Task {
            defer { diskTask = nil; activity = nil }
            do {
                let copy = Task.detached(priority: .userInitiated) {
                    try GuestDisk.importDisk(url)
                }
                try await withTaskCancellationHandler {
                    try await copy.value
                } onCancel: {
                    copy.cancel()
                }
                installed = GuestDisk.isInstalled
                if installed { setDesktopConfigured(false) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func importPairing(_ url: URL) {
        guard !busy else { return }
        activity = "Importing the pairing record…"
        jitTask = Task {
            defer {
                jitTask = nil
                activity = nil
                enableSavedPairingIfActive()
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try GuestDisk.importPairing(url)
                }.value
                hasPairing = true
                triedSavedPairing = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func pairThisDevice() {
        #if !targetEnvironment(simulator)
        guard #available(iOS 27.0, *), !busy, !running else { return }
        error = nil
        LocalDevicePairing.shared.start { [weak self] data in
            guard let self else { return }
            try GuestDisk.savePairing(data)
            self.hasPairing = true
            self.triedSavedPairing = false
            Task { self.enableSavedPairingIfActive() }
        }
        #endif
    }

    func enableSavedPairingIfActive() {
        #if !targetEnvironment(simulator)
        guard hasPairing, !triedSavedPairing, !hasXcodeDebugger,
              UIApplication.shared.applicationState == .active else { return }
        enableJIT()
        #endif
    }

    func enableJIT() {
        guard !busy, !jitReady else { return }
        #if targetEnvironment(simulator)
        error = String(cString: ubuntu_jit_status())
        #else
        guard !hasXcodeDebugger else {
            error = "To enable JIT, turn off Debug executable in the Xcode Run scheme and launch Ubuntu iOS again."
            return
        }
        if #available(iOS 27.0, *), !hasPairing, !ubuntu_debugger_attached() {
            pairThisDevice()
            return
        }
        triedSavedPairing = hasPairing
        LocalDevicePairing.shared.clearStatus()
        activity = "Connecting to this device…"
        jitTask = Task {
            defer { jitTask = nil; activity = nil }
            do {
                if ubuntu_debugger_attached() {
                    guard ubuntu_enable_jit() else { throw SetupError.message(String(cString: ubuntu_jit_status())) }
                } else {
                    guard hasPairing else {
                        throw SetupError.message("Pair this device, import a pairing record, or attach with StikDebug.")
                    }
                    #if UBUNTUIOS_EMBEDDED_VPN
                    activity = "Connecting the local VPN…"
                    try await LocalTunnel.connect()
                    #endif
                    let session = try await JITHelperSession(pairingData: Data(contentsOf: GuestDisk.pairing)) { status in
                        self.activity = status
                    }
                    defer { session.close() }
                    let clock = ContinuousClock()
                    let deadline = clock.now + .seconds(480)
                    while clock.now < deadline {
                        if session.attached && ubuntu_debugger_attached() {
                            activity = "Preparing the virtual machine…"
                            guard ubuntu_enable_jit() else {
                                throw SetupError.message(String(cString: ubuntu_jit_status()))
                            }
                            let detachDeadline = clock.now + .seconds(2)
                            while session.result == nil, clock.now < detachDeadline {
                                try await Task.sleep(for: .milliseconds(100))
                            }
                            break
                        }
                        if let result = session.result {
                            switch result {
                            case .failed(let message): throw SetupError.message(message)
                            case .finished: throw SetupError.message("The JIT helper closed before the VM was ready.")
                            }
                        }
                        try await Task.sleep(for: .milliseconds(150))
                    }
                }
                jitReady = ubuntu_jit_available()
                guard jitReady else {
                    throw SetupError.message("JIT setup timed out. Check Developer Mode and the local developer connection.")
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                self.error = error.localizedDescription
            }
        }
        #endif
    }

    func start(desktop: Bool = false) {
        guard canStart, let firmware = Bundle.main.url(forResource: "code", withExtension: "fd", subdirectory: "Firmware") else {
            if canStart { error = "The UEFI firmware is missing from this build." }
            return
        }
        do {
            try GuestDisk.prepareDesktopMedia(enabled: desktop)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let seed = FileManager.default.fileExists(atPath: GuestDisk.seed.path) ? GuestDisk.seed.path : nil
        var message = [CChar](repeating: 0, count: 256)
        let success = seed.map {
            ubuntu_start(firmware.path, GuestDisk.vars.path, GuestDisk.disk.path, $0, GuestDisk.desktopMedia.path, &message, message.count)
        } ?? ubuntu_start(firmware.path, GuestDisk.vars.path, GuestDisk.disk.path, nil, GuestDisk.desktopMedia.path, &message, message.count)
        if success {
            terminal = ConsoleBuffer()
            console = ""
            desktopBoot = desktop
            desktopReady = false
            desktopSetupAttempt = nil
            running = true
        } else {
            error = message[0] == 0 ? "Ubuntu could not start. Check JIT and try again." : String(cString: message)
        }
    }

    func runDesktopSetup(_ environment: DesktopEnvironment) {
        guard canRunDesktopSetup else { return }
        error = nil
        let attempt = DesktopSetupAttempt(id: UUID(), environment: environment)
        let command = GuestDisk.desktopSetupCommand(for: environment)
            + " ; result=$?; printf '\\nUBUNTUIOS_SETUP_\(attempt.id.uuidString)=%d\\n' \"$result\"\r"
        let bytes = Array(command.utf8)
        if bytes.withUnsafeBufferPointer({ ubuntu_write_console($0.baseAddress, $0.count) }) {
            desktopSetupAttempt = attempt
        } else {
            error = "The Ubuntu console is busy. Try running setup again."
        }
    }

    private func observeDesktopStatus() {
        let recent = console.suffix(4096)
        if let attempt = desktopSetupAttempt {
            let marker = "\nUBUNTUIOS_SETUP_\(attempt.id.uuidString)="
            if let range = recent.range(of: marker),
               let end = recent[range.upperBound...].firstIndex(of: "\n") {
                desktopSetupAttempt = nil
                if recent[range.upperBound..<end] == "0" {
                    desktopReady = true
                    setDesktopConfigured(true)
                } else {
                    error = "Desktop setup stopped. Check the console and try again."
                }
            }
        } else if !desktopReady, recent.contains("\nUbuntu iOS desktop is ready.\n") {
            desktopReady = true
            setDesktopConfigured(true)
        }
    }

    private func setDesktopConfigured(_ configured: Bool) {
        desktopConfigured = configured
        UserDefaults.standard.set(configured, forKey: "DesktopConfigured")
    }

    func shutdown() { ubuntu_shutdown() }
    func forceStop() { ubuntu_force_stop() }

    func checkpoint() {
        guard running else { return }
        DispatchQueue.global(qos: .utility).async { ubuntu_checkpoint() }
    }

    func send(_ text: String) {
        let data = Array(text.utf8)
        guard !data.isEmpty, running else { return }
        if !data.withUnsafeBufferPointer({ ubuntu_write_console($0.baseAddress, $0.count) }) {
            error = "The Ubuntu console is busy. Try sending the input again."
        }
    }

    private func readConsole() -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var all = [UInt8]()
        for _ in 0..<16 {
            let count = ubuntu_read_console(&buffer, buffer.count)
            guard count > 0 else { break }
            all.append(contentsOf: buffer.prefix(count))
        }
        return all.isEmpty ? nil : all
    }
}

private struct ConsoleBuffer {
    private var lines = [String]()
    private var current = [UInt8]()
    private var column = 0
    private var escape: [UInt8]?

    mutating func append(_ bytes: [UInt8]) -> (text: String, needsCursorReply: Bool, column: Int) {
        var cursorReply = false
        for byte in bytes {
            if escape != nil {
                escape?.append(byte)
                guard let sequence = escape else { continue }
                if sequence.count == 1 && byte == 0x5b { continue }
                if sequence.first == 0x5b && byte < 0x40 && sequence.count < 40 { continue }
                if sequence == [0x5b, 0x36, 0x6e] { cursorReply = true }
                if sequence == [0x5b, 0x32, 0x4a] {
                    // Firmware and full-screen tools can clear the display. Keep prior lines as scrollback.
                    column = 0
                    current.removeAll(keepingCapacity: true)
                }
                escape = nil
                continue
            }
            switch byte {
            case 0x1b:
                escape = []
            case 0x0d:
                column = 0
            case 0x0a:
                lines.append(String(decoding: current, as: UTF8.self))
                current.removeAll(keepingCapacity: true)
                column = 0
            case 0x08, 0x7f:
                column = max(0, column - 1)
            case 0x09:
                write(0x20)
            case 0x20...0xff:
                write(byte)
            default:
                break
            }
        }
        if lines.count > 1200 { lines.removeFirst(lines.count - 1200) }
        return ((lines + [String(decoding: current, as: UTF8.self)]).joined(separator: "\n"), cursorReply, column + 1)
    }

    private mutating func write(_ byte: UInt8) {
        guard column < 8192 else { return }
        if column < current.count { current[column] = byte }
        else { current.append(byte) }
        column += 1
    }
}
