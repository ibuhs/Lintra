// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum GuestSharing {
    static let folder = URL.documentsDirectory.appending(path: "Shared Files", directoryHint: .isDirectory)
    static let socket = URL.temporaryDirectory.appending(path: "share.sock")
    static let address = "http://10.0.2.4/"

    static func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ).filter {
            let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink == false
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func importFile(_ url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix("."),
              !name.utf8.contains(where: { $0 < 32 || $0 == 127 }) else {
            throw SetupError.message("Choose a file with a visible name and no control characters.")
        }
        try prepareFolder()
        let files = FileManager.default
        let staged = folder.appending(path: ".lintra-import-\(UUID().uuidString)")
        let destination = folder.appending(path: name)
        defer { try? files.removeItem(at: staged) }

        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var copyingError: Error?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            do {
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false else {
                    throw SetupError.message("Choose a regular file to share.")
                }
                try files.copyItem(at: source, to: staged)
            } catch {
                copyingError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyingError { throw copyingError }
        guard link(staged.path, destination.path) == 0 else {
            if errno == EEXIST { throw SetupError.message("Shared Files already contains “\(name)”.") }
            throw SetupError.message("Lintra could not add “\(name)” to Shared Files.")
        }
    }
}

struct GuestSharingScreen: View {
    let model: UbuntuModel
    let openGuestBrowser: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var importing = false
    @State private var copyingFiles = false
    @State private var clipboardStatus: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("In the Guest") {
                    Button(action: openGuestBrowser) {
                        Label(GuestSharing.address, systemImage: "arrow.up.right.square")
                            .font(.body.monospaced())
                    }
                    .accessibilityLabel("Open Shared Files in Guest Browser")
                    .disabled(!model.running || !model.desktopReady)
                    Button("Copy Address", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = GuestSharing.address
                        clipboardStatus = "Copied the guest address."
                    }
                    Text("Sign in to the guest desktop to open the sharing page. On this device, open Files → Lintra → Shared Files.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Clipboard") {
                    HStack {
                        Label("Send iOS Text", systemImage: "arrow.up.right")
                        Spacer()
                        PasteButton(payloadType: String.self) { items in
                            if let text = items.first { sendText(text) }
                        }
                        .disabled(!model.sharingAvailable)
                    }
                    Button("Copy Guest Text", systemImage: "doc.on.clipboard", action: copyGuestText)
                        .disabled(!model.sharingAvailable)
                    if let clipboardStatus {
                        Text(clipboardStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Shared Files") {
                    Button("Add from Files", systemImage: "plus") { importing = true }
                        .disabled(copyingFiles)
                    if copyingFiles { ProgressView("Copying files…") }
                    ForEach(files, id: \.self) { file in
                        ShareLink(item: file) {
                            Label(file.lastPathComponent, systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("Files & Clipboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .refreshable { reloadFiles() }
            .task {
                while !Task.isCancelled {
                    reloadFiles()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): importFiles(urls)
                case .failure(let failure): error = failure.localizedDescription
                }
            }
            .alert("Files & Clipboard", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        copyingFiles = true
        Task {
            let failures = await Task.detached(priority: .userInitiated) {
                urls.compactMap { url -> String? in
                    do {
                        try GuestSharing.importFile(url)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            }.value
            copyingFiles = false
            reloadFiles()
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        }
    }

    private func reloadFiles() {
        if let current = try? GuestSharing.files(), current != files { files = current }
    }

    private func sendText(_ text: String) {
        guard !text.utf8.contains(0), text.utf8.count <= 1024 * 1024 else {
            error = "Share plain text up to 1 MB at a time."
            return
        }
        if ubuntu_sharing_send_text(text) {
            clipboardStatus = "Sent. Choose Get iOS Text in the guest."
        } else {
            error = "Text could not be sent. Check that the guest is still running."
        }
    }

    private func copyGuestText() {
        guard let text = ubuntu_sharing_take_text() else {
            clipboardStatus = "Use Send to iOS on the guest’s sharing page first."
            return
        }
        defer { free(text) }
        guard let string = String(validatingCString: text) else {
            error = "The guest sent text that could not be decoded."
            return
        }
        UIPasteboard.general.string = string
        clipboardStatus = "Copied guest text to the iOS clipboard."
    }
}
