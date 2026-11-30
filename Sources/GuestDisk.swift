// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

enum DesktopEnvironment: String, CaseIterable {
    case xfce, gnome

    var title: String {
        switch self {
        case .xfce: "Xfce"
        case .gnome: "Ubuntu Desktop (GNOME)"
        }
    }
}

enum GuestDisk {
    static let directory = URL.applicationSupportDirectory.appending(path: "Ubuntu", directoryHint: .isDirectory)
    static let disk = directory.appending(path: "ubuntu.img")
    static let vars = directory.appending(path: "vars.fd")
    static let seed = directory.appending(path: "seed.iso")
    static let desktopMedia = directory.appending(path: "desktop.iso")
    static let pairing = URL.applicationSupportDirectory.appending(path: "DevicePairing.plist")
    static let release = URL(string: "https://cloud-images.ubuntu.com/releases/noble/release/")!
    static let filename = "ubuntu-24.04-server-cloudimg-arm64.img"
    static let size: UInt64 = 16 << 30

    static var isInstalled: Bool {
        let files = FileManager.default
        return files.fileExists(atPath: disk.path) && files.fileExists(atPath: vars.path)
    }

    static func desktopSetupCommand(for environment: DesktopEnvironment) -> String {
        #"""
        sudo /bin/sh -c 'm=$(mktemp -d); mount -o ro,nodev,nosuid,noexec /dev/disk/by-label/UBUNTUIOSGUI "$m" && /bin/bash "$m/setup.sh" \#(environment.rawValue); r=$?; umount "$m" 2>/dev/null; rmdir "$m"; exit "$r"'
        """#
    }

    static func prepareDesktopMedia(enabled: Bool) throws {
        guard let template = Bundle.main.url(forResource: "Desktop", withExtension: "iso") else {
            throw SetupError.message("The desktop setup disk is missing from this build.")
        }
        var contents = try Data(contentsOf: template)
        guard contents.count > 32_768 else { throw SetupError.message("The desktop setup disk is incomplete.") }
        // ISO 9660 leaves the first 32 KiB available as a system area.
        contents[0] = enabled ? 0x31 : 0x30
        if FileManager.default.fileExists(atPath: desktopMedia.path) {
            // Keep the inode attached to the VM across boots in this process.
            let handle = try FileHandle(forWritingTo: desktopMedia)
            defer { try? handle.close() }
            try handle.write(contentsOf: contents)
            try handle.truncate(atOffset: UInt64(contents.count))
        } else {
            try contents.write(to: desktopMedia, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
    }

    static func install(password: String, status: @escaping @MainActor (String) -> Void) async throws {
        guard GuestPassword.isValid(password) else {
            throw SetupError.message("Choose a password with at least \(GuestPassword.minimumLength) characters and at most 72 UTF-8 bytes.")
        }
        let (manifest, response) = try await URLSession.shared.data(from: release.appending(path: "SHA256SUMS"))
        try verifyResponse(response)
        guard let expected = String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map({ $0.split(whereSeparator: \.isWhitespace) })
            .first(where: { $0.count == 2 && $0[1].trimmingCharacters(in: CharacterSet(charactersIn: "*")) == filename })?.first,
            expected.count == 64 else {
            throw SetupError.message("Canonical’s checksum for the ARM64 image is unavailable.")
        }

        let (download, downloadResponse) = try await URLSession.shared.download(from: release.appending(path: filename))
        defer { try? FileManager.default.removeItem(at: download) }
        try verifyResponse(downloadResponse)
        await status("Verifying Ubuntu…")
        let source = try FileHandle(forReadingFrom: download)
        defer { try? source.close() }
        var hash = SHA256()
        while let bytes = try source.read(upToCount: 1 << 20), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw SetupError.message("The downloaded image did not match Canonical’s checksum. Try again.")
        }

        await status("Preparing Ubuntu’s disk…")
        try withStaging { stage in
            let output = stage.appending(path: "ubuntu.img")
            let code = ubuntu_expand_image(download.path, output.path, size)
            guard code == 0 else {
                let description = String(cString: strerror(code))
                throw SetupError.message("The Ubuntu disk could not be prepared. \(description)")
            }
            guard let template = Bundle.main.url(forResource: "Seed", withExtension: "iso") else {
                throw SetupError.message("The initial setup disk is missing from this build.")
            }
            let hashedPassword = Data(GuestPassword.hash(password).utf8)
            let marker = Data(("UBUNTUIOS_PASSWORD_HASH_" + String(repeating: "X", count: 82)).utf8)
            var seedImage = try Data(contentsOf: template)
            guard let range = seedImage.range(of: marker), hashedPassword.count == marker.count else {
                throw SetupError.message("The initial setup disk could not be prepared.")
            }
            seedImage.replaceSubrange(range, with: hashedPassword)
            try seedImage.write(to: stage.appending(path: "seed.iso"), options: .completeFileProtectionUntilFirstUserAuthentication)
        }
    }

    static func importDisk(_ picked: URL) throws {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        try withStaging { stage in
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(readingItemAt: picked, options: .withoutChanges, error: &coordinationError) { source in
                result = Result {
                    let input = try FileHandle(forReadingFrom: source)
                    defer { try? input.close() }
                    try input.seek(toOffset: 512)
                    guard try input.read(upToCount: 8) == Data("EFI PART".utf8) else {
                        throw SetupError.message("Choose a prepared raw ARM64 disk with a GPT partition table.")
                    }
                    try FileManager.default.copyItem(at: source, to: stage.appending(path: "ubuntu.img"))
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            try result.get()
        }
    }

    static func importPairing(_ picked: URL) throws {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: picked, options: .withoutChanges, error: &coordinationError) { source in
            result = Result {
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                guard let data = try input.read(upToCount: 1_048_577) else {
                    throw SetupError.message("Choose the pairing record for this device.")
                }
                try savePairing(data)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        try result.get()
    }

    static func savePairing(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 1_048_576,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              !plist.isEmpty else {
            throw SetupError.message("Choose the pairing record for this device.")
        }
        try FileManager.default.createDirectory(at: pairing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: pairing, options: [.atomic, .completeFileProtection])
        var privateRecord = pairing
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try privateRecord.setResourceValues(values)
    }

    private static func verifyResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == release.host else {
            throw SetupError.message("Canonical’s Ubuntu download is temporarily unavailable.")
        }
    }

    private static func withStaging(_ prepare: (URL) throws -> Void) throws {
        try Task.checkCancellation()
        let files = FileManager.default
        guard !files.fileExists(atPath: directory.path) else {
            throw SetupError.message("This app already has an Ubuntu disk.")
        }
        var stage = directory.deletingLastPathComponent().appending(path: ".ubuntu-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: stage) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try stage.setResourceValues(values)

        guard let template = Bundle.main.url(forResource: "vars-template", withExtension: "fd", subdirectory: "Firmware") else {
            throw SetupError.message("The UEFI firmware template is missing from this build.")
        }
        try files.copyItem(at: template, to: stage.appending(path: "vars.fd"))
        try prepare(stage)
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: directory)
    }
}
