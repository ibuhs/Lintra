// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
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
                .task { await model.observeVM() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.enableSavedPairingIfActive() }
            if phase == .background { model.checkpoint() }
        }
    }
}

private enum FileSelection {
    case disk(GuestRelease), pairing
}

private struct UbuntuHome: View {
    @Bindable var model: UbuntuModel
    @State private var installRelease: GuestRelease?
    @State private var accountRelease: GuestRelease?
    @State private var accountConsoleRequested = false
    @State private var sessionPresented = false
    @State private var showsDesktop = false
    @State private var returnsToDesktopAfterSetup = false
    @State private var setupOption: DesktopSetupOption?
    @State private var confirmDisplayRestart = false
    @State private var showStoreInstalled = false
    @State private var showResizeInstalled = false
    @AppStorage("ShowSessionStats") private var showSessionStats = false
    @State private var fileSelection: FileSelection = .pairing
    @State private var importing = false
    @State private var showSettings = false
    @State private var importingPairing = false
    #if !targetEnvironment(simulator)
    @ObservedObject private var pairing = LocalDevicePairing.shared
    #endif
    #if !UBUNTUIOS_EMBEDDED_VPN
    @State private var awaitingVPN = false
    #endif
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let activity = model.activity {
                        activityStatus(activity)
                    }
                    ForEach(GuestRelease.allCases) { release in
                        machine(release)
                    }
                    if !model.jitReady && !model.installedReleases.isEmpty && !model.running {
                        Text("Enable JIT in Settings to start a guest.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 610)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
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
                                  openResizeSetup: { openConsole(returnsToDesktop: true, setupOption: .resize) })
                } else {
                    TerminalScreen(model: model, openDesktop: model.desktopBoot && model.running ? openDesktop : nil,
                                   showsDesktopSetup: returnsToDesktopAfterSetup, setupOption: setupOption)
                }
            }
            .onChange(of: model.desktopReady) { _, ready in
                if ready && returnsToDesktopAfterSetup && setupOption == nil { openDesktop() }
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
        .alert("Lintra", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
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

            if model.installedReleases.contains(release) {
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
                    primaryButton("Open \(release.name) Desktop", symbol: "desktopcomputer", action: openDesktop)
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
                    model.start(release)
                    if model.running {
                        if release.usesFirstBootWizard { openDesktop() }
                        else { openConsole() }
                    }
                }
                .disabled(!model.canStart(release))
                primaryButton("Start \(release.name) Desktop", symbol: "desktopcomputer") {
                    model.start(release, desktop: true)
                    if model.running { openDesktop() }
                }
                .disabled(!model.canStart(release))
            } else {
                if release.installer != nil {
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
                if #available(iOS 27.0, *) {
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
                        symbol: "bolt", title: model.jitReady ? "JIT Enabled" : "Enable JIT",
                        subtitle: model.jitReady ? "Ready for this app session" : "Requires Developer Mode and a local developer connection",
                        accessory: model.jitReady ? "checkmark" : "chevron.right"
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.busy || model.jitReady)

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
            Image(release.icon)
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
