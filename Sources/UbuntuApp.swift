// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct UbuntuApp: App {
    @State private var model = UbuntuModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if !targetEnvironment(simulator)
        _ = LocalDevicePairing.shared
        #endif
    }

    var body: some Scene {
        WindowGroup {
            UbuntuHome(model: model)
                .task {
                    model.enableSavedPairingIfActive()
                    await model.observeVM()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    model.enableSavedPairingIfActive()
                    model.resumeSteamAudio()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.checkpoint() }
        }
    }
}

private enum FileSelection {
    case disk(GuestRelease), pairing
}

private struct UbuntuHome: View {
    @Bindable var model: UbuntuModel
    @State private var gamepad = GuestGamepad()
    @State private var installRelease: GuestRelease?
    @State private var deleteRelease: GuestRelease?
    @State private var accountRelease: GuestRelease?
    @State private var accountConsoleRequested = false
    @State private var sessionPresented = false
    @State private var showsDesktop = false
    @State private var returnsToDesktopAfterSetup = false
    @State private var setupOption: DesktopSetupOption?
    @State private var confirmDisplayRestart = false
    @State private var showStoreInstalled = false
    @State private var showResizeInstalled = false
    @State private var steamFrameDiskSelection = 64
    @AppStorage("ShowSessionStats") private var showSessionStats = false
    @AppStorage(UbuntuModel.guestMemoryKey) private var guestMemory = UbuntuModel.automaticMemory
    @AppStorage(UbuntuModel.steamFramePerformanceKey) private var steamFramePerformance = false
    @State private var fileSelection: FileSelection = .pairing
    @State private var importing = false
    @State private var showSettings = false
    @State private var showSharing = false
    @State private var launchSharingBrowser = false
    @State private var openSharingPage = false
    @State private var importingPairing = false
    #if !targetEnvironment(simulator)
    @ObservedObject private var pairing = LocalDevicePairing.shared
    #endif
    #if !UBUNTUIOS_EMBEDDED_VPN
    @State private var awaitingVPN = false
    #endif
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                #if LINTRA_CLASSIC_HOME
                classicHome
                #else
                GuestCardHome {
                    if let activity = model.activity {
                        activityStatus(activity)
                    }
                } card: { release in
                    guestCard(release)
                } footer: {
                    jitHint
                }
                #endif
            }
            .navigationTitle("Lintra")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !model.installedReleases.isEmpty {
                        if model.running && model.activeRelease?.usesFirstBootWizard == true {
                            Button("Guest Display", systemImage: "display", action: openDesktop)
                        } else {
                            Button("Console", systemImage: "terminal") { openConsole() }
                        }
                    }
                }
            }
        }
        .tint(.primary)
        .onChange(of: sessionPresented && model.running && scenePhase == .active, initial: true) { _, active in
            gamepad.setActive(active)
        }
        #if !UBUNTUIOS_EMBEDDED_VPN
        .onOpenURL { url in
            guard url.scheme == "ubuntuios", awaitingVPN else { return }
            awaitingVPN = false
            model.enableJIT()
        }
        #endif
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Toggle(isOn: $showSessionStats) {
                            Label("Show RAM and Thermal Status", systemImage: "gauge.with.dots.needle.33percent")
                        }
                        guestMemorySetting
                        if model.installedReleases.contains(.steamFrame) {
                            steamFramePerformanceSetting
                            steamFrameDiskSetting
                        }
                        developerConnection
                    }
                    .frame(maxWidth: 610)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showSettings = false }
                    }
                }
            }
            .fileImporter(isPresented: $importingPairing, allowedContentTypes: [.data, .item]) { result in
                switch result {
                case .success(let url): model.importPairing(url)
                case .failure(let error): model.error = error.localizedDescription
                }
            }
        }
        .sheet(item: $installRelease) { release in
            GuestAccountSheet(release: release, installation: true, username: release.login) { username, password in
                model.install(release, username: username, password: password)
            }
        }
        .sheet(item: $accountRelease, onDismiss: {
            if accountConsoleRequested {
                accountConsoleRequested = false
                openConsole()
            }
        }) { release in
            GuestAccountSheet(
                release: release, installation: false, username: model.username(for: release) ?? "",
                canRename: model.canRenameAccount(for: release),
                rename: !release.usesFirstBootWizard ? { current, new in
                    accountConsoleRequested = model.requestAccountRename(from: current, to: new, for: release)
                } : nil
            ) { username, _ in
                model.saveUsername(username.isEmpty ? nil : username, for: release)
            }
        }
        .fullScreenCover(isPresented: $sessionPresented) {
            Group {
                if showsDesktop {
                    DesktopScreen(model: model, openConsole: { openConsole() },
                                  openSetupConsole: { openConsole(returnsToDesktop: true) },
                                  openDisplayUpdate: openDisplayUpdate,
                                  openStoreSetup: { openConsole(returnsToDesktop: true, setupOption: .store) },
                                  openResizeSetup: { openConsole(returnsToDesktop: true, setupOption: .resize) },
                                  openSharing: { showSharing = true }, openSharingPage: $openSharingPage)
                } else {
                    TerminalScreen(model: model, openDesktop: model.desktopBoot && model.running ? openDesktop : nil,
                                   showsDesktopSetup: returnsToDesktopAfterSetup, setupOption: setupOption,
                                   openSharing: { showSharing = true })
                }
            }
            .sheet(isPresented: $showSharing, onDismiss: {
                guard launchSharingBrowser else { return }
                launchSharingBrowser = false
                guard model.running, model.desktopReady else { return }
                openDesktop()
                openSharingPage = true
            }) {
                GuestSharingScreen(model: model) {
                    launchSharingBrowser = true
                    showSharing = false
                }
            }
            .onChange(of: model.desktopReady) { _, ready in
                let applyingSteamFrameDisk = model.activeRelease == .steamFrame && model.steamFrameDiskResizePending
                if ready && returnsToDesktopAfterSetup && setupOption == nil && !applyingSteamFrameDisk { openDesktop() }
            }
            .onChange(of: model.steamFrameDiskResizePending) { _, pending in
                if !pending && model.activeRelease == .steamFrame && model.running && model.desktopReady
                    && returnsToDesktopAfterSetup {
                    openDesktop()
                }
            }
            .onChange(of: model.desktopSetupAttempt) { attempt, current in
                guard let attempt, current == nil, model.running, model.error == nil else { return }
                if attempt.option == .display {
                    confirmDisplayRestart = true
                } else if model.desktopReady && returnsToDesktopAfterSetup {
                    openDesktop()
                    showStoreInstalled = attempt.option == .store
                    showResizeInstalled = attempt.option == .resize
                }
            }
            .alert("Software is ready", isPresented: $showStoreInstalled) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Open Software from Ubuntu’s applications menu. If it was already open, sign out of the Ubuntu desktop and back in to load Flathub.")
            }
            .alert("Display resizing is ready", isPresented: $showResizeInstalled) {
                Button("Shut Down Ubuntu", action: model.shutdown)
                Button("OK", role: .cancel) {}
            } message: {
                Text("Sign out of the Ubuntu desktop and back in, or restart Ubuntu, to enable automatic resizing.")
            }
            .alert("Restart Ubuntu to apply display modes", isPresented: $confirmDisplayRestart) {
                Button("Shut Down Ubuntu", action: model.shutdown)
                Button("Later", role: .cancel) {}
            } message: {
                Text("Save any open work before shutting down. Then start that release in desktop mode and choose a resolution in Ubuntu’s display settings.")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            switch result {
            case .success(let url):
                switch fileSelection {
                case .disk(let release): model.importDisk(url, for: release)
                case .pairing: model.importPairing(url)
                }
            case .failure(let error):
                model.error = error.localizedDescription
            }
        }
        .alert("Delete virtual machine?", isPresented: Binding(
            get: { deleteRelease != nil },
            set: { if !$0 { deleteRelease = nil } }
        ), presenting: deleteRelease) { release in
            Button("Delete VM", role: .destructive) { model.deleteGuest(release) }
            Button("Cancel", role: .cancel) {}
        } message: { release in
            Text("This permanently deletes \(release.title) and all files saved inside it.")
        }
        .alert("Lintra", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var classicHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let installation = model.installation {
                    activityStatus("\(installation.release.name) · \(installation.progress.title)")
                } else if let activity = model.activity {
                    activityStatus(activity)
                }
                ForEach(GuestRelease.allCases) { release in
                    machine(release)
                }
                jitHint
            }
            .frame(maxWidth: 610)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder private var jitHint: some View {
        if !model.jitReady && !model.installedReleases.isEmpty && !model.running {
            Text("Enable JIT in Settings to start a guest.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func activityStatus(_ activity: String) -> some View {
        HStack(spacing: 11) {
            ProgressView()
            Text(activity).font(.subheadline)
            Spacer(minLength: 0)
            if model.installing {
                Button("Cancel", role: .cancel, action: model.cancelInstall)
            }
        }
    }

    private func machine(_ release: GuestRelease) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            GuestIdentity(release: release)

            if model.installedReleases.contains(release) && !release.hasBuiltInInterface {
                Button {
                    accountRelease = release
                } label: {
                    HStack(spacing: 10) {
                        Label("Console Username", systemImage: "person.crop.circle")
                        Spacer(minLength: 8)
                        if let username = model.username(for: release) {
                            Text(username).font(.subheadline.monospaced())
                        } else {
                            Text("Set Autofill")
                        }
                        Image(systemName: "pencil").accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.accountRename != nil && model.activeRelease == release)
            }

            if model.running && model.activeRelease == release {
                if model.desktopBoot {
                    primaryButton(release.hasBuiltInInterface ? "Open \(release.name)" : "Open \(release.name) Desktop",
                                  symbol: "desktopcomputer", action: openDesktop)
                    if model.needsDisplayModesUpdate {
                        primaryButton("Update Display Modes", symbol: "display", action: openDisplayUpdate)
                    }
                }
                if release.usesFirstBootWizard && !model.desktopBoot {
                    primaryButton("Open \(release.name) Display", symbol: "display", action: openDesktop)
                }
                if !release.usesFirstBootWizard {
                    primaryButton("Open \(release.name) Console", symbol: "terminal") { openConsole() }
                }
                Label("Running", systemImage: "circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
            } else if model.installedReleases.contains(release) {
                primaryButton("Start \(release.name)", symbol: "play.fill") {
                    startGuest(release)
                }
                .disabled(!model.canStart(release))
                if release.supportsDesktop {
                    primaryButton("Start \(release.name) Desktop", symbol: "desktopcomputer") {
                        startGuest(release, desktop: true)
                    }
                    .disabled(!model.canStart(release))
                }
            } else {
                if release.hasBuiltInInterface {
                    primaryButton("Install \(release.name)", symbol: "arrow.down") {
                        model.install(release, username: "", password: "")
                    }
                    .disabled(model.busy || model.running)
                } else if release.installer != nil {
                    primaryButton("Install \(release.name)", symbol: "arrow.down") { installRelease = release }
                        .disabled(model.busy || model.running)
                    Button {
                        choose(.disk(release))
                    } label: {
                        Label("Import a prepared disk", systemImage: "folder")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || model.running)
                } else {
                    Text("Use a bootable UEFI ARM64 disk with a serial console.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    primaryButton("Import \(release.name) Disk", symbol: "folder") { choose(.disk(release)) }
                        .disabled(model.busy || model.running)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
    }

    private var guestMemorySetting: some View {
        let available = Int(ubuntu_available_guest_ram_mb())
        let configured = Int(ubuntu_configured_guest_ram_mb())
        return VStack(alignment: .leading, spacing: 8) {
            Picker(selection: $guestMemory) {
                Text("Auto").tag(UbuntuModel.automaticMemory)
                ForEach(UbuntuModel.guestMemoryOptions, id: \.self) { memory in
                    let size = Double(memory) / 1024
                    Text("\(size, format: .number.precision(.fractionLength(0...1))) GiB")
                        .tag(memory)
                        .disabled(configured == 0 && memory > available && memory != guestMemory)
                }
            } label: {
                Label("VM Memory", systemImage: "memorychip")
            }
            .disabled(model.running || model.busy)
            if configured > 0 {
                let size = Double(configured) / 1024
                Text("Lintra has assigned \(size, format: .number.precision(.fractionLength(0...1))) GiB. Close and reopen Lintra to apply a different size.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                let maximum = Double(available) / 1024
                let automaticMaximum = Double(UBUNTU_MAX_AUTO_GUEST_RAM_MB) / 1024
                Text("Auto uses up to \(automaticMaximum, format: .number) GiB. The current limit for a new VM is \(maximum, format: .number.precision(.fractionLength(0...1))) GiB.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var steamFramePerformanceSetting: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $steamFramePerformance) {
                Label("SteamOS Performance Mode", systemImage: "speedometer")
            }
            Text("Uses two virtual CPUs and an 800 × 600 display to reduce Steam and Plasma’s rendering workload. Applies the next time you start Plasma.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var steamFrameDiskSetting: some View {
        if let capacity = model.steamFrameDiskCapacity {
            let choices = GuestDisk.steamFrameDiskSizeOptionsGiB.filter { UInt64($0) << 30 > capacity }
            let selection = Binding(
                get: { choices.contains(steamFrameDiskSelection) ? steamFrameDiskSelection : choices.first ?? 0 },
                set: { steamFrameDiskSelection = $0 }
            )
            VStack(alignment: .leading, spacing: 10) {
                let size = Double(capacity) / Double(UInt64(1) << 30)
                LabeledContent {
                    Text("\(size, format: .number.precision(.fractionLength(0...1))) GiB")
                } label: {
                    Label("SteamOS VM Disk", systemImage: "internaldrive")
                }
                if model.growingSteamFrameDisk {
                    ProgressView("Expanding the virtual disk…")
                } else if model.steamFrameDiskResizePending {
                    Text("Start SteamOS and sign in to finish expanding its home storage.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let issue = model.steamFrameDiskIssue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                }
                if !choices.isEmpty {
                    Picker("New Capacity", selection: selection) {
                        ForEach(choices, id: \.self) { size in Text("\(size) GiB").tag(size) }
                    }
                    Button("Expand Disk", systemImage: "arrow.up.right.and.arrow.down.left") {
                        model.growSteamFrameDisk(toGiB: selection.wrappedValue)
                    }
                    .buttonStyle(.glass)
                    .disabled(!model.canGrowSteamFrameDisk)
                }
                Text(model.running ? "Shut down the running guest to change this size."
                     : "The disk uses device storage as SteamOS writes data. Capacity can only increase.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func guestCard(_ release: GuestRelease) -> some View {
        let installed = model.installedReleases.contains(release)
        let running = model.running && model.activeRelease == release
        let desktopLabel = release == .steamFrame ? "Plasma" : "Desktop"
        let hasFiles = model.hasGuestFiles(release)
        let canImport = !installed && !release.hasBuiltInInterface && release.installer != nil
        let installation = model.installation
        return GuestCatalogCard(release: release, installed: installed, running: running, hasOptions: hasFiles || canImport) {
            if installed && release == .steamFrame {
                Button("VM Disk Size", systemImage: "internaldrive") { showSettings = true }
            }
            if installed && !release.hasBuiltInInterface {
                Button {
                    accountRelease = release
                } label: {
                    Label(model.username(for: release).map { "Console Username (\($0))" } ?? "Set Console Username",
                          systemImage: "person.crop.circle")
                }
                .disabled(model.accountRename != nil && model.activeRelease == release)
            }
            if canImport {
                Button("Import a Prepared Disk", systemImage: "folder") { choose(.disk(release)) }
                    .disabled(model.busy || model.running)
            }
            if running && model.desktopBoot && model.needsDisplayModesUpdate {
                Button("Update Display Modes", systemImage: "display", action: openDisplayUpdate)
            }
            if hasFiles {
                Button("Delete VM", systemImage: "trash", role: .destructive) { deleteRelease = release }
                    .disabled(!model.canDelete(release))
            }
        } actions: {
            if let installation, installation.release == release {
                cardInstallationStatus(installation)
            } else if running {
                if release.usesFirstBootWizard || model.desktopBoot {
                    cardButton(release.hasBuiltInInterface ? "Open" : desktopLabel, symbol: "desktopcomputer",
                               accessibility: "Open \(release.name) Display", action: openDesktop)
                }
                if !release.usesFirstBootWizard && !release.hasBuiltInInterface {
                    cardButton("Console", symbol: "terminal", accessibility: "Open \(release.name) Console",
                               primary: !model.desktopBoot) { openConsole() }
                }
            } else if installed {
                cardButton("Start", symbol: "play.fill", accessibility: "Start \(release.name)") {
                    startGuest(release)
                }
                .disabled(!model.canStart(release))
                if release.supportsDesktop {
                    cardButton(desktopLabel, symbol: "desktopcomputer", accessibility: "Start \(release.name) \(desktopLabel)",
                               primary: false) { startGuest(release, desktop: true) }
                        .disabled(!model.canStart(release))
                }
            } else if release.hasBuiltInInterface || release.installer != nil {
                cardButton("Install", symbol: "arrow.down", accessibility: "Install \(release.name)") {
                    if release.hasBuiltInInterface {
                        model.install(release, username: "", password: "")
                    } else {
                        installRelease = release
                    }
                }
                .disabled(model.busy || model.running)
            } else {
                cardButton("Import Disk", symbol: "folder", accessibility: "Import \(release.name) Disk") {
                    choose(.disk(release))
                }
                .disabled(model.busy || model.running)
            }
        }
    }

    private func cardInstallationStatus(_ installation: GuestInstallation) -> some View {
        let progress = installation.progress
        return HStack(spacing: 8) {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    if let percent = progress.percent {
                        Text(progress.title)
                        Spacer(minLength: 0)
                        Text((Double(percent) / 100).formatted(.percent))
                            .monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                        Text(progress.title)
                    }
                }
                if let percent = progress.percent {
                    ProgressView(value: Double(percent), total: 100)
                }
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.black)
            .tint(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(installation.release.name) \(progress.title)")
            .accessibilityValue(progress.percent.map { (Double($0) / 100).formatted(.percent) } ?? "")

            Button("Cancel \(installation.release.name) installation", systemImage: "xmark", role: .cancel,
                   action: model.cancelInstall)
                .labelStyle(.iconOnly)
                .buttonStyle(GuestCardButtonStyle(primary: false))
                .frame(width: 44)
                .disabled(progress == .cancelling)
        }
    }

    private func cardButton(
        _ title: String, symbol: String, accessibility: String, primary: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(GuestCardButtonStyle(primary: primary))
        .accessibilityLabel(accessibility)
    }

    private func startGuest(_ release: GuestRelease, desktop: Bool = false) {
        model.start(release, desktop: desktop)
        guard model.running else { return }
        if release == .steamFrame && model.steamFrameDiskResizePending {
            openConsole(returnsToDesktop: desktop)
        } else if desktop || release.usesFirstBootWizard || model.desktopBoot {
            openDesktop()
        } else {
            openConsole()
        }
    }

    private var developerConnection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Developer Connection").font(.title3).foregroundStyle(.secondary).padding(.leading, 4)
            #if !targetEnvironment(simulator)
            if pairing.isRunning {
                pairingProgress
            }
            #endif
            VStack(spacing: 0) {
                #if !targetEnvironment(simulator)
                if #available(iOS 27.0, *), model.hasJITHelper {
                    Button {
                        model.pairThisDevice()
                    } label: {
                        SettingsRow(
                            symbol: "iphone.gen3", title: model.hasPairing ? "Pair Again" : "Pair This Device",
                            subtitle: "Approve in iOS Developer Mode", accessory: "chevron.right"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || model.running)

                    Divider().padding(.leading, 65)
                }
                #endif
                Button {
                    model.enableJIT()
                } label: {
                    SettingsRow(
                        symbol: "bolt",
                        title: model.jitReady ? "JIT Enabled" : (model.hasJITHelper ? "Enable JIT" : "Enable JIT with StikDebug"),
                        subtitle: model.jitReady ? "Ready for this app session" : (
                            model.hasJITHelper ? "Requires Developer Mode and a local developer connection" :
                                "Set up StikDebug and connect your local VPN first."
                        ),
                        accessory: model.jitReady ? "checkmark" : (model.hasJITHelper ? "chevron.right" : "arrow.up.forward")
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.busy || model.jitReady)

                if model.hasJITHelper {
                    Divider().padding(.leading, 65)

                    Button {
                        importingPairing = true
                    } label: {
                        SettingsRow(
                            symbol: "doc", title: "Pairing Record",
                            subtitle: model.hasPairing ? "Saved · Tap to replace" : "Import from Files", accessory: "chevron.right"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || model.running)

                    #if !UBUNTUIOS_EMBEDDED_VPN
                    Divider().padding(.leading, 65)

                    Button {
                        awaitingVPN = true
                        openURL(URL(string: "localdevvpn://enable?scheme=ubuntuios")!) { accepted in
                            if !accepted {
                                awaitingVPN = false
                                model.error = "Open LocalDevVPN and connect before enabling JIT."
                            }
                        }
                    } label: {
                        SettingsRow(symbol: "network", title: "Connect LocalDevVPN", subtitle: nil, accessory: "arrow.up.forward")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                    #endif
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
            #if !targetEnvironment(simulator)
            if !pairing.isRunning && !pairing.status.isEmpty {
                Text(pairing.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
            #endif
        }
    }

    #if !targetEnvironment(simulator)
    private var pairingProgress: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(pairing.status).font(.subheadline)
            if let pin = pairing.pin {
                Text(pin)
                    .font(.title.monospacedDigit().weight(.semibold))
                    .privacySensitive()
                    .accessibilityLabel("Pairing code")
                    .accessibilityValue(pin)
            } else {
                ProgressView()
            }
            Button("Cancel Pairing", role: .cancel, action: pairing.cancel)
                .buttonStyle(.glass)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
    }
    #endif

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glassProminent)
        .tint(.primary)
    }

    private func openDisplayUpdate() {
        openConsole(returnsToDesktop: true, setupOption: .display)
    }

    private func openConsole(returnsToDesktop: Bool = false, setupOption: DesktopSetupOption? = nil) {
        returnsToDesktopAfterSetup = returnsToDesktop
        self.setupOption = setupOption
        showsDesktop = false
        sessionPresented = true
    }

    private func openDesktop() {
        returnsToDesktopAfterSetup = false
        setupOption = nil
        showsDesktop = true
        sessionPresented = true
    }

    private func choose(_ selection: FileSelection) {
        fileSelection = selection
        importing = true
    }
}

private struct GuestCardHome<Status: View, Card: View, Footer: View>: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All Distros", ubuntu = "Ubuntu", debian = "Debian", fedora = "Fedora"

        var id: Self { self }
        var release: GuestRelease? {
            switch self {
            case .all: nil
            case .ubuntu: .noble
            case .debian: .debian
            case .fedora: .fedora
            }
        }

        func includes(_ guest: GuestRelease) -> Bool {
            switch self {
            case .all: true
            case .ubuntu: guest.isUbuntu
            case .debian, .fedora: guest == release
            }
        }
    }

    @ViewBuilder var status: () -> Status
    @ViewBuilder var card: (GuestRelease) -> Card
    @ViewBuilder var footer: () -> Footer
    @State private var filter = Filter.all
    @State private var search = ""
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var colorScheme

    private var releases: [GuestRelease] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return GuestRelease.allCases.filter { release in
            filter.includes(release) && (query.isEmpty || release.title.localizedStandardContains(query))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Run Linux distros on your devices.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                if horizontalSizeClass == .regular && !dynamicType.isAccessibilitySize {
                    HStack(spacing: 14) {
                        filters
                        searchField.frame(width: 240)
                    }
                } else {
                    VStack(spacing: 10) {
                        filters
                        searchField
                    }
                }
                status()
                if releases.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(releases) { release in
                            card(release)
                        }
                    }
                }
                footer()
            }
            .frame(maxWidth: 920)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background {
            LinearGradient(
                colors: [Color.indigo.opacity(colorScheme == .dark ? 0.16 : 0.09),
                         Color(.systemBackground), Color.blue.opacity(colorScheme == .dark ? 0.13 : 0.10)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    private var columns: [GridItem] {
        if dynamicType.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)]
    }

    private var filters: some View {
        let shape = Capsule()
        return ViewThatFits(in: .horizontal) {
            filterButtons(horizontalPadding: 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            filterButtons(horizontalPadding: 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal) {
                filterButtons(horizontalPadding: 6)
            }
            .scrollIndicators(.hidden)
        }
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
    }

    private func filterButtons(horizontalPadding: CGFloat) -> some View {
        let selectionColor = colorScheme == .dark ? Color.white : Color(white: 0.16)
        let selectionText = colorScheme == .dark ? Color.black : Color.white
        return HStack(spacing: 4) {
            ForEach(Filter.allCases) { option in
                Button {
                    filter = option
                } label: {
                    HStack(spacing: 7) {
                        if let icon = option.release?.icon {
                            Image(icon).resizable().scaledToFit().frame(width: 19, height: 19)
                                .accessibilityHidden(true)
                        }
                        Text(option.rawValue)
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, horizontalPadding)
                    .frame(minHeight: 44)
                    .foregroundStyle(filter == option ? selectionText : Color.primary)
                    .background(filter == option ? selectionColor : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(filter == option ? .isSelected : [])
            }
        }
        .padding(4)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search distros", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .glassEffect(.regular, in: Capsule())
    }
}

private struct GuestCatalogCard<Options: View, Actions: View>: View {
    let release: GuestRelease
    let installed: Bool
    let running: Bool
    let hasOptions: Bool
    @ViewBuilder var options: () -> Options
    @ViewBuilder var actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                (release.icon.map { Image($0) } ?? Image(systemName: release.fallbackSymbol))
                    .renderingMode(release == .debian || release == .kali ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 58, height: 58)
                    .background {
                        if release.isUbuntu || release == .fedora {
                            Circle().fill(.white).frame(width: 49, height: 49)
                        }
                    }
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if installed {
                    Label {
                        Text(running ? "Running" : "Installed")
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(.green)
                    }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.28), in: Capsule())
                }
                if hasOptions {
                    Menu(content: options) {
                        Label("\(release.name) Options", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .font(.body.weight(.bold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .tint(.white)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(release.title)
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if dynamicType.isAccessibilitySize {
                    descriptionText
                } else {
                    descriptionText.lineLimit(2, reservesSpace: true)
                }
            }
            let tagLayout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            tagLayout { tags }
            let actionLayout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            actionLayout { actions() }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 25)
            GuestCardBackdrop(hue: hue)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.32)) }
                .shadow(color: Color(hue: hue, saturation: 0.7, brightness: 0.42).opacity(0.24),
                        radius: 13, y: 7)
        }
    }

    private var descriptionText: some View {
        Text(description)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.94))
    }

    @ViewBuilder private var tags: some View {
        tag("ARM64", symbol: "cpu")
        if release.isUbuntu {
            tag("LTS", symbol: "shield.lefthalf.filled")
        }
    }

    private func tag(_ name: String, symbol: String) -> some View {
        Label(name, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.white.opacity(0.18), in: Capsule())
    }

    private var hue: Double {
        switch release {
        case .noble, .resolute: 0.055
        case .debian: 0.96
        case .fedora: 0.59
        case .alpine: 0.53
        case .freebsd: 0.99
        case .armbian: 0.09
        case .centos: 0.76
        case .arch: 0.55
        case .kali: 0.63
        case .lineageOS: 0.44
        case .steamFrame: 0.67
        }
    }

    private var description: String {
        switch release {
        case .noble: "A long-term support release for everyday Linux use."
        case .resolute: "Ubuntu LTS with a newer desktop and package base."
        case .debian: "A stable, general-purpose Linux distribution."
        case .fedora: "A Linux distribution with recent open-source software."
        case .alpine: "A lightweight Linux system built on musl and BusyBox."
        case .freebsd: "A Unix-like operating system from the BSD family."
        case .armbian: "A Debian-based Linux system for ARM devices."
        case .centos: "A Linux platform tracking upcoming Red Hat Enterprise Linux changes."
        case .arch: "A rolling-release Linux distribution for ARM devices."
        case .kali: "Kali’s ARM64 cloud image with an optional Xfce desktop."
        case .lineageOS: "An Android-based system with a touch interface."
        case .steamFrame: "Console and experimental Plasma desktop for a prepared Steam Frame disk."
        }
    }
}

private struct GuestCardBackdrop: View {
    let hue: Double

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hue: hue, saturation: 0.94, brightness: 0.76),
                         Color(hue: hue < 0.2 || hue > 0.9 ? 0.79 : hue, saturation: 0.71, brightness: 0.22)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height
                Path { path in
                    path.move(to: CGPoint(x: 0, y: height * 0.84))
                    path.addCurve(to: CGPoint(x: width, y: height * 0.21),
                                  control1: CGPoint(x: width * 0.49, y: height * 1.03),
                                  control2: CGPoint(x: width * 0.57, y: height * 0.23))
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.addLine(to: CGPoint(x: 0, y: height))
                    path.closeSubpath()
                }
                .fill(.linearGradient(
                    colors: [Color(hue: hue, saturation: 0.86, brightness: 1).opacity(0.55), .clear],
                    startPoint: .topTrailing, endPoint: .bottomLeading
                ))
                Path { path in
                    path.move(to: CGPoint(x: 0, y: height * 0.92))
                    path.addCurve(to: CGPoint(x: width, y: height * 0.38),
                                  control1: CGPoint(x: width * 0.51, y: height * 1.03),
                                  control2: CGPoint(x: width * 0.61, y: height * 0.43))
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.addLine(to: CGPoint(x: 0, y: height))
                    path.closeSubpath()
                }
                .fill(.linearGradient(colors: [.black.opacity(0.13), .black.opacity(0.46)],
                                      startPoint: .topTrailing, endPoint: .bottomLeading))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct GuestCardButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .foregroundStyle(primary ? Color.black : Color.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 6)
            .background(primary ? .white.opacity(0.96) : .white.opacity(0.20),
                        in: RoundedRectangle(cornerRadius: 14))
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.52)
    }
}

struct SessionStatsBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let bytes = ubuntu_app_memory_bytes()
            let memory = bytes == 0 ? "Unavailable" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
            HStack(spacing: 10) {
                Label("App RAM \(memory)", systemImage: "memorychip")
                Label(thermalDescription, systemImage: "thermometer.medium")
            }
            .font(.caption2.weight(.medium).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(.black.opacity(0.82), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("session.stats")
        }
        .allowsHitTesting(false)
    }

    private var thermalDescription: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Thermal Normal"
        case .fair: "Thermal Fair"
        case .serious: "Thermal Serious"
        case .critical: "Thermal Critical"
        @unknown default: "Thermal Unknown"
        }
    }
}

private struct SettingsRow: View {
    let symbol: String
    let title: String
    let subtitle: String?
    let accessory: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 29)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Image(systemName: accessory)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

private struct GuestIdentity: View {
    let release: GuestRelease

    var body: some View {
        HStack(spacing: 16) {
            (release.icon.map { Image($0) } ?? Image(systemName: release.fallbackSymbol))
                .resizable()
                .scaledToFit()
                .frame(width: 54, height: 54)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(release.title).font(.title2.weight(.semibold))
                Text("ARM64").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct GuestAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var username: String
    @State private var password = ""
    let release: GuestRelease
    let installation: Bool
    let initialUsername: String
    let canRename: Bool
    let rename: ((String, String) -> Void)?
    let save: (String, String) -> Void

    init(release: GuestRelease, installation: Bool, username: String, canRename: Bool = false,
         rename: ((String, String) -> Void)? = nil,
         save: @escaping (String, String) -> Void) {
        self.release = release
        self.installation = installation
        self.initialUsername = username
        self._username = State(initialValue: username)
        self.canRename = canRename
        self.rename = rename
        self.save = save
    }

    private var usesWizard: Bool { installation && release.usesFirstBootWizard }
    private var validUsername: Bool { installation ? GuestUsername.canCreate(username) : GuestUsername.isValid(username) }
    private var canSave: Bool { usesWizard || (validUsername && (!installation || GuestPassword.isValid(password))) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    GuestIdentity(release: release)
                    if usesWizard {
                        Text("Create your username and password in Armbian’s first-boot setup. You can save that username in Lintra afterward.")
                            .foregroundStyle(.secondary)
                    } else {
                        if !installation {
                            Text("Lintra can enter an existing guest username at console login. Sign in with the password already set for that account.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(installation ? "Username" : "Autofill Username", systemImage: "person.crop.circle")
                                    .font(.subheadline.weight(.semibold))
                                GuestUsernameField(title: installation ? "Username" : "Existing Guest Username", username: $username)
                                if !validUsername && !username.isEmpty {
                                    Text(GuestUsername.isValid(username)
                                         ? "Choose a regular account name."
                                         : "Start with a lowercase letter. Use up to \(GuestUsername.maximumLength) lowercase letters, numbers, hyphens, or underscores.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if installation {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("Password", systemImage: "lock").font(.subheadline.weight(.semibold))
                                    SecureField("At least \(GuestPassword.minimumLength) characters", text: $password)
                                        .textContentType(.newPassword)
                                        .accessibilityLabel("Guest password")
                                }
                            }
                        }
                        .padding(20)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
                        if installation && release == .freebsd {
                            Text("This password also unlocks root in the desktop setup console.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if !installation && release == .arch {
                            Text("The Arch disk provided for Lintra starts with username `alarm` and password `alarm`.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if installation {
                        Text("Lintra will download the official ARM64 image and create a virtual disk.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        save(usesWizard ? "" : username, password)
                        password = ""
                        dismiss()
                    } label: {
                        Label(installation ? "Install \(release.name)" : "Save Autofill Username",
                              systemImage: installation ? "arrow.down" : "checkmark")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.primary)
                    .disabled(!canSave)
                    if !installation && !initialUsername.isEmpty {
                        Button("Turn Off Autofill", systemImage: "keyboard.badge.ellipsis") {
                            save("", "")
                            dismiss()
                        }
                        .buttonStyle(.glass)
                    }
                    if let rename {
                        NavigationLink {
                            GuestRenameForm(release: release, currentUsername: initialUsername, canRename: canRename) { current, new in
                                rename(current, new)
                                dismiss()
                            }
                        } label: {
                            Label("Rename Guest Account", systemImage: "pencil")
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.glass)
                    }
                    if !installation && !release.usesFirstBootWizard {
                        Text("To set a new password, sign in to the guest console and choose Guest Options → Change Guest Password.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 566)
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
            .navigationTitle(installation ? "Set Up Guest" : "Guest Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct GuestUsernameField: View {
    let title: String
    @Binding var username: String

    var body: some View {
        TextField(title, text: $username)
            .font(.body.monospaced())
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(title)
    }
}

private struct GuestRenameForm: View {
    let release: GuestRelease
    let canRename: Bool
    let rename: (String, String) -> Void
    @State var currentUsername: String
    @State private var newUsername = ""

    init(release: GuestRelease, currentUsername: String, canRename: Bool, rename: @escaping (String, String) -> Void) {
        self.release = release
        self.canRename = canRename
        self.rename = rename
        _currentUsername = State(initialValue: currentUsername)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Change an existing account inside \(release.name). Its current password and home folder carry over.")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 14) {
                    Text("Current Guest Username").font(.subheadline.weight(.semibold))
                    GuestUsernameField(title: "Current Guest Username", username: $currentUsername)
                    Divider()
                    Text("New Guest Username").font(.subheadline.weight(.semibold))
                    GuestUsernameField(title: "New Guest Username", username: $newUsername)
                }
                .padding(20)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
                if release == .arch {
                    Text("If you imported the Arch disk provided for Lintra, the original account is `alarm`.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    rename(currentUsername, newUsername)
                } label: {
                    Label("Continue to Guest Console", systemImage: "terminal")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .disabled(!canRename || !GuestUsername.isValid(currentUsername) || currentUsername == "root"
                          || !GuestUsername.canCreate(newUsername) || newUsername == currentUsername)
                if !canRename {
                    Text("Enable JIT and make the guest console available to continue.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 566)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Rename Guest Account")
        .navigationBarTitleDisplayMode(.inline)
    }
}
