// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import AVFoundation
import Network
import Observation
import UIKit

struct DesktopSetupAttempt: Equatable {
    let id: UUID
    let option: DesktopSetupOption
}

struct GuestAccountRename {
    let id = UUID()
    let old: String
    let new: String
    var submitted = false
}

struct GuestInstallation {
    let release: GuestRelease
    var progress: GuestInstallProgress = .downloading()
}

@MainActor @Observable
final class UbuntuModel {
    static let guestMemoryKey = "GuestRAMMiB"
    static let steamFramePerformanceKey = "SteamFramePerformanceMode"
    static let automaticMemory = Int(UBUNTU_AUTO_GUEST_RAM)
    static let guestMemoryOptions = Array(stride(
        from: Int(UBUNTU_DEFAULT_GUEST_RAM_MB),
        through: Int(UBUNTU_MAX_GUEST_RAM_MB),
        by: Int(UBUNTU_GUEST_RAM_STEP_MB)
    ))

    private(set) var installedReleases = Set(GuestRelease.allCases.filter { GuestDisk(release: $0).isInstalled })
    private var usernames = Dictionary(uniqueKeysWithValues: GuestRelease.allCases.compactMap { release in
        GuestDisk(release: release).savedUsername.map { (release, $0) }
    })
    private(set) var activeRelease: GuestRelease?
    private(set) var hasPairing = FileManager.default.fileExists(atPath: GuestDisk.pairing.path)
    private(set) var jitReady = false
    private(set) var running = false
    private(set) var activity: String?
    private(set) var installation: GuestInstallation?
    private(set) var console = ""
    private(set) var desktopBoot = false
    private(set) var desktopReady = false
    private var configuredDesktops = Set(GuestRelease.allCases.filter {
        UserDefaults.standard.bool(forKey: $0.desktopPreference)
    })
    private var resizableDesktops = Set(GuestRelease.allCases.filter {
        $0.isUbuntu && UserDefaults.standard.bool(forKey: $0.displayResizePreference)
    })
    private var requestedDisplayMode: GuestDisplayMode?
    private(set) var desktopSetupAttempt: DesktopSetupAttempt?
    private(set) var accountRename: GuestAccountRename?
    private(set) var steamFrameDiskCapacity = GuestDisk(release: .steamFrame).steamFrameDiskSizeBytes
    private(set) var steamFrameDiskResizePending = GuestDisk(release: .steamFrame).steamFrameDiskResizePending
    private(set) var steamFrameDiskIssue: String?
    var error: String?
    private var diskTask: Task<Void, Never>?
    private var deleting = false
    private(set) var growingSteamFrameDisk = false
    private var steamFrameDiskResizeAttempt: UUID?
    private var triedSteamFrameDiskResize = false
    private var jitTask: Task<Void, Never>?
    private var terminal = ConsoleBuffer()
    private var bootUsername: String?
    private var submittedBootUsername = false
    private var observing = false
    private var virtualDisplayActive = false
    private var triedSavedPairing = false

    var hasJITHelper: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        JITHelperSession.isAvailable
        #endif
    }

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
    func canStart(_ release: GuestRelease) -> Bool {
        installedReleases.contains(release) && jitReady && !running && !busy
    }
    var desktopConfigured: Bool { activeRelease.map { configuredDesktops.contains($0) } ?? false }
    var displayResizingConfigured: Bool { activeRelease.map { resizableDesktops.contains($0) } ?? false }
    var installing: Bool { diskTask != nil && !deleting && !growingSteamFrameDisk }
    var canGrowSteamFrameDisk: Bool {
        installedReleases.contains(.steamFrame) && steamFrameDiskCapacity != nil && !running && !busy
    }
    var steamFrameDiskSessionStatus: String? {
        guard running, activeRelease == .steamFrame, steamFrameDiskResizePending else { return nil }
        if let steamFrameDiskIssue { return steamFrameDiskIssue }
        if steamFrameDiskResizeAttempt != nil { return "Expanding SteamOS home storage…" }
        return "Sign in to SteamOS to finish expanding its disk."
    }
    var needsDisplayModesUpdate: Bool { activeRelease?.isUbuntu == true && desktopConfigured && !virtualDisplayActive }
    var showsUbuntuDesktopOptions: Bool { activeRelease?.isUbuntu == true }
    var sharingAvailable: Bool { running && ubuntu_sharing_available() }
    var canRunDesktopSetup: Bool {
        running && desktopBoot && activeRelease?.desktopOptions.isEmpty == false && desktopSetupAttempt == nil && consoleAtShell
    }
    var canShowDesktopLog: Bool {
        showsUbuntuDesktopOptions && desktopReady && canRunDesktopSetup && accountRename == nil
    }
    private var consoleAtShell: Bool {
        guard
              let line = console.split(separator: "\n", omittingEmptySubsequences: false).last else { return false }
        return GuestUsername.isShellPrompt(line)
    }
    var canSubmitAccountRename: Bool { running && accountRename?.submitted == false && consoleAtShell }
    var canChangeGuestPassword: Bool {
        running && activeRelease?.hasBuiltInInterface == false && consoleAtShell && desktopSetupAttempt == nil
            && accountRename == nil && steamFrameDiskResizeAttempt == nil
    }
    var waitingForLoginPassword: Bool {
        submittedBootUsername && consoleAtPasswordPrompt
    }
    private var consoleAtPasswordPrompt: Bool {
        console.split(separator: "\n", omittingEmptySubsequences: false).last?
            .trimmingCharacters(in: .whitespaces).lowercased() == "password:"
    }

    func username(for release: GuestRelease) -> String? { usernames[release] }

    func saveUsername(_ username: String?, for release: GuestRelease) {
        guard installedReleases.contains(release), !release.hasBuiltInInterface else { return }
        do {
            try GuestDisk(release: release).saveUsername(username)
            usernames[release] = username
        } catch {
            self.error = error.localizedDescription
        }
    }

    func canRenameAccount(for release: GuestRelease) -> Bool {
        guard !release.usesFirstBootWizard, !release.hasBuiltInInterface else { return false }
        guard release != .steamFrame || !steamFrameDiskResizePending else { return false }
        return accountRename == nil && (canStart(release) || (running && activeRelease == release && desktopSetupAttempt == nil))
    }

    func requestAccountRename(from old: String, to new: String, for release: GuestRelease) -> Bool {
        guard canRenameAccount(for: release), GuestUsername.isValid(old), old != "root",
              GuestUsername.canCreate(new), new != old else { return false }
        if !running {
            let rootLogin = release == .freebsd && FileManager.default.fileExists(atPath: GuestDisk(release: release).seed.path)
            start(release, loginOverride: rootLogin ? "root" : old)
        }
        guard running, activeRelease == release else { return false }
        accountRename = GuestAccountRename(old: old, new: new)
        return true
    }

    func submitAccountRename() {
        guard canSubmitAccountRename, let activeRelease, var request = accountRename else { return }
        let command = GuestDisk.usernameRenameCommand(for: activeRelease, old: request.old, new: request.new, id: request.id)
        guard !command.isEmpty, writeConsole(command + "\r") else { return }
        request.submitted = true
        accountRename = request
    }

    func cancelAccountRename() {
        if accountRename?.submitted == false { accountRename = nil }
    }

    private func observeAccountRename() {
        guard let request = accountRename, request.submitted, let activeRelease else { return }
        let recent = console.suffix(4096)
        guard let marker = recent.range(of: "\nUBUNTUIOS_RENAME_\(request.id.uuidString)="),
              let end = recent[marker.upperBound...].firstIndex(of: "\n") else { return }
        accountRename = nil
        if recent[marker.upperBound..<end] == "0" {
            saveUsername(request.new, for: activeRelease)
        } else {
            error = "The guest account could not be renamed. Check the console and try again."
        }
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
            #if !targetEnvironment(simulator)
            if !hasJITHelper, jitTask == nil, !jitReady, !hasXcodeDebugger, ubuntu_debugger_attached() {
                jitReady = ubuntu_enable_jit()
            }
            #endif
            if let data = readConsole(), !data.isEmpty {
                let wasWaitingForLoginPassword = waitingForLoginPassword
                let result = terminal.append(data)
                console = result.text
                if wasWaitingForLoginPassword && !consoleAtPasswordPrompt { submittedBootUsername = false }
                if desktopBoot { observeDesktopStatus() }
                if accountRename?.submitted == true { observeAccountRename() }
                if activeRelease == .steamFrame && steamFrameDiskResizePending { observeSteamFrameDiskResize() }
                if result.needsCursorReply {
                    writeConsole("\u{1B}[1;\(result.column)R")
                }
                if let username = bootUsername,
                   let line = console.split(separator: "\n", omittingEmptySubsequences: false).last,
                   GuestUsername.isLoginPrompt(line), writeConsole(username + "\r") {
                    bootUsername = nil
                    submittedBootUsername = true
                }
            }
            let live = ubuntu_is_running()
            if running && !live {
                if activeRelease == .steamFrame { deactivateSteamAudio() }
                desktopSetupAttempt = nil
                accountRename = nil
                steamFrameDiskResizeAttempt = nil
                bootUsername = nil
                submittedBootUsername = false
                let reason = ubuntu_exit_reason()
                if reason != 0 { error = "\(activeRelease?.name ?? "The guest") stopped unexpectedly. VM exit code \(reason)." }
            }
            running = live
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    func install(_ release: GuestRelease, username: String, password: String) {
        guard !installedReleases.contains(release), !busy, !running else { return }
        let disk = GuestDisk(release: release)
        installation = GuestInstallation(release: release)
        diskTask = Task {
            defer {
                diskTask = nil
                installation = nil
            }
            do {
                try await disk.install(username: username, password: password) { progress in
                    guard self.installation?.progress != .cancelling else { return }
                    self.installation?.progress = progress
                }
                if disk.isInstalled {
                    installedReleases.insert(release)
                    usernames[release] = disk.savedUsername
                    setDesktopConfigured(false, for: release)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancelInstall() {
        guard installing else { return }
        diskTask?.cancel()
        if installation != nil {
            installation?.progress = .cancelling
        } else {
            activity = "Cancelling…"
        }
    }

    func hasGuestFiles(_ release: GuestRelease) -> Bool {
        installedReleases.contains(release) || GuestDisk(release: release).hasFiles
    }

    func canDelete(_ release: GuestRelease) -> Bool {
        !busy && !(running && activeRelease == release)
    }

    func growSteamFrameDisk(toGiB target: Int) {
        guard canGrowSteamFrameDisk, let existingSize = steamFrameDiskCapacity,
              GuestDisk.steamFrameDiskSizeOptionsGiB.contains(target), UInt64(target) << 30 > existingSize else { return }
        let disk = GuestDisk(release: .steamFrame)
        var message = [CChar](repeating: 0, count: 256)
        guard ubuntu_detach_guest_storage(disk.disk.path, &message, message.count) else {
            steamFrameDiskIssue = message[0] == 0 ? "Shut down SteamOS before expanding its disk." : String(cString: message)
            return
        }
        growingSteamFrameDisk = true
        steamFrameDiskIssue = nil
        diskTask = Task {
            defer {
                steamFrameDiskResizePending = disk.steamFrameDiskResizePending
                diskTask = nil
                growingSteamFrameDisk = false
            }
            do {
                steamFrameDiskCapacity = try await Task.detached(priority: .userInitiated) {
                    try disk.growSteamFrameDisk(toGiB: target)
                }.value
            } catch {
                steamFrameDiskCapacity = disk.steamFrameDiskSizeBytes
                steamFrameDiskIssue = "Could not finish expanding the SteamOS disk. \(error.localizedDescription)"
            }
        }
    }

    private func observeSteamFrameDiskResize() {
        if let attempt = steamFrameDiskResizeAttempt {
            let recent = console.suffix(4096)
            guard let marker = recent.range(of: "\nLINTRA_STEAM_DISK_\(attempt.uuidString)="),
                  let end = recent[marker.upperBound...].firstIndex(of: "\n") else { return }
            steamFrameDiskResizeAttempt = nil
            if recent[marker.upperBound..<end] == "0" {
                do {
                    try GuestDisk(release: .steamFrame).clearSteamFrameDiskResizePending()
                    steamFrameDiskResizePending = false
                } catch {
                    steamFrameDiskIssue = "SteamOS expanded its home storage. Lintra could not clear the pending status."
                }
            } else {
                steamFrameDiskIssue = "SteamOS could not finish expanding its disk. See the console for details."
            }
            return
        }
        guard !triedSteamFrameDiskResize, consoleAtShell else { return }
        triedSteamFrameDiskResize = true
        let id = UUID()
        if writeConsole(GuestDisk.steamFrameDiskResizeCommand(id: id) + "\r") {
            steamFrameDiskResizeAttempt = id
        } else {
            steamFrameDiskIssue = "Could not send the resize command. Restart SteamOS to retry."
        }
    }

    func deleteGuest(_ release: GuestRelease) {
        guard canDelete(release), hasGuestFiles(release) else { return }
        let disk = GuestDisk(release: release)
        var message = [CChar](repeating: 0, count: 256)
        guard ubuntu_detach_guest_storage(disk.disk.path, &message, message.count) else {
            error = message[0] == 0 ? "Shut down \(release.name) before deleting it." : String(cString: message)
            return
        }
        deleting = true
        activity = "Deleting \(release.name)…"
        diskTask = Task {
            defer {
                diskTask = nil
                deleting = false
                activity = nil
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    if disk.hasFiles { try FileManager.default.removeItem(at: disk.directory) }
                }.value
            } catch {
                self.error = "Could not delete \(release.name). \(error.localizedDescription)"
            }
            // If an interrupted removal leaves files, the menu still offers Delete VM.
            if !disk.isInstalled {
                installedReleases.remove(release)
                usernames[release] = nil
                setDesktopConfigured(false, for: release)
                if release == .steamFrame {
                    steamFrameDiskCapacity = nil
                    steamFrameDiskIssue = nil
                    steamFrameDiskResizePending = false
                }
                if activeRelease == release {
                    activeRelease = nil
                    terminal = ConsoleBuffer()
                    console = ""
                    desktopBoot = false
                    desktopReady = false
                    requestedDisplayMode = nil
                    virtualDisplayActive = false
                }
            }
        }
    }

    func importDisk(_ url: URL, for release: GuestRelease) {
        guard !installedReleases.contains(release), !busy, !running else { return }
        let disk = GuestDisk(release: release)
        activity = "Importing the \(release.title) disk…"
        diskTask = Task {
            defer { diskTask = nil; activity = nil }
            do {
                let copy = Task.detached(priority: .userInitiated) {
                    try disk.importDisk(url)
                }
                try await withTaskCancellationHandler {
                    try await copy.value
                } onCancel: {
                    copy.cancel()
                }
                if disk.isInstalled {
                    installedReleases.insert(release)
                    usernames[release] = disk.savedUsername
                    setDesktopConfigured(false, for: release)
                    if release == .steamFrame {
                        steamFrameDiskCapacity = disk.steamFrameDiskSizeBytes
                        steamFrameDiskResizePending = disk.steamFrameDiskResizePending
                    }
                }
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
        guard #available(iOS 27.0, *), hasJITHelper, !busy, !running else { return }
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
        guard hasJITHelper, hasPairing, !triedSavedPairing, !hasXcodeDebugger,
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
            error = "To enable JIT, turn off Debug executable in the Xcode Run scheme and launch Lintra again."
            return
        }
        if !ubuntu_debugger_attached() {
            if !hasJITHelper {
                openStikDebug()
                return
            }
            if #available(iOS 27.0, *), !hasPairing {
                pairThisDevice()
                return
            }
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
                    guard hasJITHelper else { throw SetupError.message("Enable JIT with StikDebug.") }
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

    #if !targetEnvironment(simulator)
    private func openStikDebug() {
        guard let bundleID = Bundle.main.bundleIdentifier,
              let scriptURL = Bundle.main.url(forResource: "henge-jit", withExtension: "js"),
              let script = try? Data(contentsOf: scriptURL) else {
            error = "Lintra could not load its StikDebug connection settings."
            return
        }
        let scriptData = script.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        var request = URLComponents()
        request.scheme = "stikjit"
        request.host = "enable-jit"
        request.queryItems = [
            URLQueryItem(name: "bundle-id", value: bundleID),
            URLQueryItem(name: "pid", value: String(getpid())),
            URLQueryItem(name: "script-data", value: scriptData),
        ]
        guard let url = request.url else {
            error = "Lintra could not open StikDebug."
            return
        }
        UIApplication.shared.open(url) { opened in
            if !opened {
                self.error = "Install and set up StikDebug, then connect your local VPN and try again."
            }
        }
    }
    #endif

    func start(_ release: GuestRelease, desktop: Bool = false, loginOverride: String? = nil) {
        guard !desktop || release.supportsDesktop else { return }
        guard canStart(release), let firmware = Bundle.main.url(forResource: "code", withExtension: "fd", subdirectory: "Firmware") else {
            if canStart(release) { error = "The UEFI firmware is missing from this build." }
            return
        }
        let builtInInterface = release.hasBuiltInInterface
        do {
            try GuestDisk.prepareDesktopMedia(enabled: desktop)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let disk = GuestDisk(release: release)
        let secondary = builtInInterface ? disk.userDataDisk.path
            : FileManager.default.fileExists(atPath: disk.seed.path) ? disk.seed.path : nil
        let usesVirtIOStorage = release == .armbian || builtInInterface
        let playbackAudio = release == .steamFrame
        let steamPerformance = playbackAudio && desktop
            && UserDefaults.standard.bool(forKey: Self.steamFramePerformanceKey)
        let selectedMemory = UserDefaults.standard.integer(forKey: Self.guestMemoryKey)
        let memory = Self.guestMemoryOptions.contains(selectedMemory) ? selectedMemory : Self.automaticMemory
        let sharingPage = Bundle.main.url(forResource: "GuestSharing", withExtension: "html")
        let shareDirectory = sharingPage != nil && (try? GuestSharing.prepareFolder()) != nil ? GuestSharing.folder.path : ""
        var message = [CChar](repeating: 0, count: 256)
        if playbackAudio { activateSteamAudio() }
        let success = secondary.map {
            ubuntu_start(firmware.path, disk.vars.path, disk.disk.path, $0, builtInInterface, GuestDisk.desktopMedia.path,
                         release == .freebsd, release == .steamFrame, usesVirtIOStorage, builtInInterface,
                         steamPerformance, playbackAudio, UInt32(memory),
                         shareDirectory, GuestSharing.socket.path, sharingPage?.path ?? "", &message, message.count)
        } ?? ubuntu_start(firmware.path, disk.vars.path, disk.disk.path, nil, false, GuestDisk.desktopMedia.path,
                          release == .freebsd, release == .steamFrame, usesVirtIOStorage, false,
                          steamPerformance, playbackAudio, UInt32(memory),
                          shareDirectory, GuestSharing.socket.path, sharingPage?.path ?? "", &message, message.count)
        if success {
            activeRelease = release
            if release.usesFirstBootWizard || builtInInterface { ubuntu_prefer_virtual_display(true) }
            terminal = ConsoleBuffer()
            console = ""
            let freeBSDSetup = desktop && release == .freebsd && secondary != nil && !configuredDesktops.contains(release)
            bootUsername = loginOverride ?? (freeBSDSetup ? "root" : usernames[release])
            if release == .steamFrame {
                triedSteamFrameDiskResize = false
                steamFrameDiskIssue = nil
                if steamFrameDiskResizePending && bootUsername == nil { bootUsername = "steamos" }
            }
            submittedBootUsername = false
            desktopBoot = desktop || builtInInterface
            virtualDisplayActive = false
            desktopReady = builtInInterface
            desktopSetupAttempt = nil
            requestedDisplayMode = nil
            running = true
        } else {
            if playbackAudio { deactivateSteamAudio() }
            error = message[0] == 0 ? "\(release.name) could not start. Check JIT and try again." : String(cString: message)
        }
    }

    private func activateSteamAudio() {
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try audio.setActive(true)
        } catch {
            self.error = "Lintra could not start SteamOS audio. \(error.localizedDescription)"
        }
    }

    func resumeSteamAudio() {
        guard running && activeRelease == .steamFrame else { return }
        activateSteamAudio()
    }

    private func deactivateSteamAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func runDesktopSetup(_ option: DesktopSetupOption) {
        guard canRunDesktopSetup, let activeRelease,
              option != .wayland || activeRelease == .noble else { return }
        error = nil
        let attempt = DesktopSetupAttempt(id: UUID(), option: option)
        desktopSetupAttempt = attempt
        guard activeRelease == .kali, option == .xfce else {
            submitDesktopSetup(attempt, for: activeRelease)
            return
        }
        Task {
            let address = await Task.detached(priority: .userInitiated) { Self.resolveKaliMirror() }.value
            guard desktopSetupAttempt == attempt, running, self.activeRelease == activeRelease else { return }
            guard consoleAtShell else {
                desktopSetupAttempt = nil
                error = "Return to the Kali shell and try installing Xfce again."
                return
            }
            submitDesktopSetup(attempt, for: activeRelease, kaliMirrorAddress: address)
        }
    }

    private func submitDesktopSetup(
        _ attempt: DesktopSetupAttempt, for release: GuestRelease, kaliMirrorAddress: IPv4Address? = nil
    ) {
        let command = GuestDisk.desktopSetupCommand(for: attempt.option, release: release, completionID: attempt.id,
                                                    kaliMirrorAddress: kaliMirrorAddress)
        if !writeConsole(command + "\r") { desktopSetupAttempt = nil }
    }

    nonisolated private static func resolveKaliMirror() -> IPv4Address? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("kali.download", nil, &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }
        var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let address = result.pointee
        guard getnameinfo(address.ai_addr, address.ai_addrlen, &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return IPv4Address(String(cString: host))
    }

    private func observeDesktopStatus() {
        let recent = console.suffix(4096)
        if let activeRelease, !resizableDesktops.contains(activeRelease),
           recent.contains("\nUbuntu iOS automatic display resizing is available.\n") {
            resizableDesktops.insert(activeRelease)
            UserDefaults.standard.set(true, forKey: activeRelease.displayResizePreference)
        }
        if !virtualDisplayActive,
           recent.contains("\nUbuntu iOS virtual display is active.\n") || recent.contains("\nLintra virtual display is active.\n") {
            ubuntu_prefer_virtual_display(true)
            virtualDisplayActive = true
        }
        if let attempt = desktopSetupAttempt {
            let marker = "\nUBUNTUIOS_SETUP_\(attempt.id.uuidString)="
            if let range = recent.range(of: marker),
               let end = recent[range.upperBound...].firstIndex(of: "\n") {
                let status = recent[range.upperBound..<end]
                if status == "0" {
                    desktopReady = true
                    if let activeRelease { setDesktopConfigured(true, for: activeRelease) }
                } else {
                    error = "Desktop setup stopped. Check the console and try again."
                }
                desktopSetupAttempt = nil
            }
        } else if !desktopReady, desktopSetupAttempt == nil,
                  recent.contains("\nUbuntu iOS desktop is ready.\n") || recent.contains("\nLintra desktop is ready.\n") {
            desktopReady = true
            if let activeRelease { setDesktopConfigured(true, for: activeRelease) }
        }
    }

    private func setDesktopConfigured(_ configured: Bool, for release: GuestRelease) {
        if configured { configuredDesktops.insert(release) }
        else {
            configuredDesktops.remove(release)
            resizableDesktops.remove(release)
            UserDefaults.standard.removeObject(forKey: release.displayResizePreference)
        }
        UserDefaults.standard.set(configured, forKey: release.desktopPreference)
    }

    func requestAutomaticDisplayMode(_ mode: GuestDisplayMode?) {
        guard running, desktopBoot, desktopReady, requestedDisplayMode != mode else { return }
        do {
            try GuestDisk.writeDisplayMode(mode)
            requestedDisplayMode = mode
        } catch {
            self.error = "Could not send the display size to the guest."
        }
    }

    func shutdown() { ubuntu_shutdown() }
    func forceStop() { ubuntu_force_stop() }

    func showDesktopLog() {
        guard canShowDesktopLog else { return }
        send(#"systemctl --user --failed --no-pager; journalctl --user -b --no-pager -o cat -n 16 -u 'org.gnome.Shell@*.service' -u 'gnome-session-*.service'"# + "\r")
    }

    func checkpoint() {
        guard running else { return }
        DispatchQueue.global(qos: .utility).async { ubuntu_checkpoint() }
    }

    func send(_ text: String) {
        guard !text.isEmpty, running else { return }
        bootUsername = nil
        writeConsole(text)
    }

    func pasteConsoleText(_ text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t"
        }) else {
            error = "The clipboard contains terminal control characters."
            return
        }
        if terminal.bracketedPaste {
            send("\u{1B}[200~" + normalized + "\u{1B}[201~")
        } else if normalized.contains("\n") || normalized.contains("\t") {
            error = "Paste one line at a time into this console prompt."
        } else {
            send(normalized)
        }
    }

    @discardableResult
    private func writeConsole(_ text: String) -> Bool {
        let data = Array(text.utf8)
        guard !data.isEmpty, running else { return false }
        if !data.withUnsafeBufferPointer({ ubuntu_write_console($0.baseAddress, $0.count) }) {
            error = "The guest console is busy. Try sending the input again."
            return false
        }
        return true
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
    private(set) var bracketedPaste = false
    private var lines = [String]()
    private var current = [UInt8]()
    private var column = 0
    private var escape: [UInt8]?
    private var readingOSC = false
    private var oscEscape = false

    mutating func append(_ bytes: [UInt8]) -> (text: String, needsCursorReply: Bool, column: Int) {
        var cursorReply = false
        for byte in bytes {
            if readingOSC {
                let terminated = byte == 0x07 || (oscEscape && byte == 0x5c)
                if terminated || byte == 0x0a || byte == 0x0d {
                    readingOSC = false
                    oscEscape = false
                    if terminated { continue }
                } else {
                    oscEscape = byte == 0x1b
                    continue
                }
            }
            if escape != nil {
                if escape?.isEmpty == true && byte == 0x5d {
                    readingOSC = true
                    escape = nil
                    continue
                }
                escape?.append(byte)
                guard let sequence = escape else { continue }
                if sequence.count == 1 && byte == 0x5b { continue }
                if sequence.first == 0x5b && byte < 0x40 && sequence.count < 40 { continue }
                if sequence == [0x5b, 0x36, 0x6e] { cursorReply = true }
                if sequence == Array("[?2004h".utf8) { bracketedPaste = true }
                if sequence == Array("[?2004l".utf8) || sequence == [0x63] { bracketedPaste = false }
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
