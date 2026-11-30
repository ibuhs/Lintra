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
    case disk, pairing
}

private struct UbuntuHome: View {
    @Bindable var model: UbuntuModel
    @State private var installSheet = false
    @State private var sessionPresented = false
    @State private var showsDesktop = false
    @State private var returnsToDesktopAfterSetup = false
    @State private var fileSelection: FileSelection = .disk
    @State private var importing = false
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
                    machine
                    developerConnection
                }
                .frame(maxWidth: 610)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Ubuntu iOS")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.installed {
                        Button("Console", systemImage: "terminal") { openConsole() }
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
        .sheet(isPresented: $installSheet) { InstallSheet { model.install(password: $0) } }
        .fullScreenCover(isPresented: $sessionPresented) {
            Group {
                if showsDesktop {
                    DesktopScreen(model: model, openConsole: { openConsole() }) {
                        openConsole(returnsToDesktop: true)
                    }
                } else {
                    TerminalScreen(model: model, openDesktop: model.desktopBoot && model.running ? openDesktop : nil,
                                   showsDesktopSetup: returnsToDesktopAfterSetup)
                }
            }
            .onChange(of: model.desktopReady) { _, ready in
                if ready && returnsToDesktopAfterSetup { openDesktop() }
            }
            .onChange(of: model.desktopSetupAttempt) { attempt, current in
                if attempt != nil && current == nil && model.desktopReady && model.error == nil && returnsToDesktopAfterSetup {
                    openDesktop()
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
            switch result {
            case .success(let url):
                if fileSelection == .disk { model.importDisk(url) }
                else { model.importPairing(url) }
            case .failure(let error):
                model.error = error.localizedDescription
            }
        }
        .alert("Ubuntu iOS", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var machine: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color(.white))
                    .frame(width: 54, height: 54)
                    .background(Color(red: 0.76, green: 0.25, blue: 0.10), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Ubuntu Server").font(.title2.weight(.semibold))
                    Text("24.04 LTS · ARM64").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if let activity = model.activity {
                HStack(spacing: 11) {
                    ProgressView()
                    Text(activity).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                if model.installing {
                    Button("Cancel", role: .cancel) { model.cancelInstall() }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                }
            } else if model.running {
                if model.desktopBoot {
                    primaryButton("Open Desktop", symbol: "desktopcomputer", action: openDesktop)
                }
                primaryButton("Open Console", symbol: "terminal") { openConsole() }
                Label("Running", systemImage: "circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
            } else if model.installed {
                primaryButton("Start Ubuntu", symbol: "play.fill") {
                    model.start()
                    if model.running { openConsole() }
                }
                .disabled(!model.canStart)
                primaryButton("Start Ubuntu Desktop", symbol: "desktopcomputer") {
                    model.start(desktop: true)
                    if model.running { openDesktop() }
                }
                .disabled(!model.canStart)
                if !model.jitReady { Text("Enable JIT to start Ubuntu.").font(.footnote).foregroundStyle(.secondary) }
            } else {
                primaryButton("Install Ubuntu", symbol: "arrow.down") { installSheet = true }
                    .disabled(model.busy)
                Button {
                    choose(.disk)
                } label: {
                    Label("Import a prepared disk", systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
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
                    choose(.pairing)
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

    private func openConsole(returnsToDesktop: Bool = false) {
        returnsToDesktopAfterSetup = returnsToDesktop
        showsDesktop = false
        sessionPresented = true
    }

    private func openDesktop() {
        returnsToDesktopAfterSetup = false
        showsDesktop = true
        sessionPresented = true
    }

    private func choose(_ selection: FileSelection) {
        fileSelection = selection
        importing = true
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

private struct InstallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    let install: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Username", value: "ubuntu")
                    SecureField("Ubuntu password", text: $password)
                        .textContentType(.newPassword)
                } header: {
                    Text("Guest Login")
                } footer: {
                    Text("Use at least \(GuestPassword.minimumLength) characters to unlock your local Ubuntu console.")
                }
                Section {
                    Text("Download Ubuntu Server 24.04 LTS from Canonical. The virtual disk grows as you use it, up to 16 GiB.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Install Ubuntu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Install") {
                        install(password)
                        password = ""
                        dismiss()
                    }
                    .disabled(!GuestPassword.isValid(password))
                }
            }
        }
    }
}
