// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation
import Network
import ZIPFoundation

enum GuestInstallProgress: Equatable, Sendable {
    case downloading(percent: Int? = nil)
    case verifying
    case preparing
    case cancelling

    var title: String {
        switch self {
        case .downloading: "Downloading…"
        case .verifying: "Verifying…"
        case .preparing: "Preparing VM…"
        case .cancelling: "Cancelling…"
        }
    }

    var percent: Int? {
        if case .downloading(let percent) = self { return percent }
        return nil
    }
}

private final class GuestDownloadTaskObserver: NSObject, URLSessionTaskDelegate {
    private let tasks: AsyncStream<URLSessionTask>.Continuation

    init(tasks: AsyncStream<URLSessionTask>.Continuation) {
        self.tasks = tasks
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        tasks.yield(task)
        tasks.finish()
    }
}

enum DesktopSetupOption: String, CaseIterable {
    case xfce, gnome, display, resize, store, wayland

    var title: String {
        switch self {
        case .xfce: "Xfce"
        case .gnome: "Ubuntu Desktop (GNOME)"
        case .display: "Update Display Modes"
        case .resize: "Set Up Display Resizing"
        case .store: "Install App Store"
        case .wayland: "Try GNOME on Wayland"
        }
    }

    var progressTitle: String {
        switch self {
        case .display: "Updating display modes…"
        case .resize: "Setting up display resizing…"
        case .store: "Installing Ubuntu’s app store…"
        case .wayland: "Starting GNOME on Wayland…"
        case .xfce, .gnome: "Installing \(title)…"
        }
    }
}

enum GuestRelease: String, CaseIterable, Identifiable {
    case steamFrame
    case noble = "24.04"
    case resolute = "26.04"
    case debian, fedora, alpine, freebsd, armbian, centos, arch, kali, lineageOS

    var id: Self { self }
    var version: String { rawValue }
    var isUbuntu: Bool { self == .noble || self == .resolute }
    var usesFirstBootWizard: Bool { self == .armbian }
    var hasBuiltInInterface: Bool { self == .lineageOS }
    var supportsDesktop: Bool { self == .steamFrame || !desktopOptions.isEmpty }
    var name: String {
        switch self {
        case .noble, .resolute: "Ubuntu \(version)"
        case .debian: "Debian 13"
        case .fedora: "Fedora 45"
        case .alpine: "Alpine Linux 3.24"
        case .freebsd: "FreeBSD 15.1"
        case .armbian: "Armbian 26.11"
        case .centos: "CentOS Stream 10"
        case .arch: "Arch Linux ARM"
        case .kali: "Kali Linux"
        case .lineageOS: "LineageOS"
        case .steamFrame: "SteamOS"
        }
    }
    var title: String {
        if isUbuntu { return "\(name) LTS" }
        return hasBuiltInInterface ? "LineageOS 24.0" : name
    }
    var icon: String? {
        switch self {
        case .noble, .resolute: "UbuntuLogo"
        case .debian: "DebianLogo"
        case .fedora: "FedoraLogo"
        case .alpine: "AlpineLogo"
        case .freebsd: "FreeBSDLogo"
        case .armbian: "ArmbianLogo"
        case .centos: "CentOSLogo"
        case .arch: "ArchLinuxARMLogo"
        case .kali: "KaliLogo"
        case .steamFrame: "SteamLogo"
        case .lineageOS: nil
        }
    }
    var fallbackSymbol: String { self == .steamFrame ? "gamecontroller" : "apps.iphone" }
    var directoryName: String {
        switch self {
        case .noble: "Ubuntu"
        case .resolute: "Ubuntu-26.04"
        case .steamFrame: "Steam-Frame-OS"
        default: name.replacingOccurrences(of: " ", with: "-")
        }
    }
    var login: String {
        switch self {
        case .noble, .resolute: "ubuntu"
        case .debian, .armbian: "debian"
        case .fedora: "fedora"
        case .alpine: "alpine"
        case .freebsd: "freebsd"
        case .centos: "cloud-user"
        case .arch: "alarm"
        case .kali: "kali"
        case .lineageOS, .steamFrame: ""
        }
    }
    var desktopPreference: String {
        switch self {
        case .noble: "DesktopConfigured"
        case .resolute: "DesktopConfigured-26.04"
        default: "DesktopConfigured-\(rawValue)"
        }
    }
    var desktopOptions: [DesktopSetupOption] {
        switch self {
        case .noble: [.xfce, .gnome]
        case .resolute, .centos: [.gnome]
        case .lineageOS, .steamFrame: []
        default: [.xfce]
        }
    }
    var displayResizePreference: String { "DesktopResizeConfigured-\(version)" }

    var installer: GuestImage? {
        switch self {
        case .noble, .resolute:
            let codename = self == .noble ? "noble" : "resolute"
            return GuestImage(
                base: "https://cloud-images.ubuntu.com/releases/\(codename)/release/",
                filename: "ubuntu-\(version)-server-cloudimg-arm64.img", manifest: "SHA256SUMS"
            )
        case .debian:
            // Keep the manifest and its mirrored image on the same immutable build.
            let build = "20261123-2671"
            return GuestImage(
                base: "https://cloud.debian.org/images/cloud/trixie/\(build)/",
                filename: "debian-13-generic-arm64-\(build).qcow2", manifest: "SHA512SUMS",
                allowsImageMirrors: true
            )
        case .fedora:
            return GuestImage(
                base: "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Cloud/aarch64/images/",
                filename: "Fedora-Cloud-Base-Generic-45-1.4.aarch64.qcow2",
                checksum: "1632acc8bc14d45b6c9596a0acc71b070d3748d1abdcf1a519be5c983bb0286c"
            )
        case .alpine:
            let image = "alpine-3.24.4-aarch64-cloudinit-r0.qcow2"
            return GuestImage(
                base: "https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/cloud/",
                filename: image, manifest: "\(image).sha512"
            )
        case .freebsd:
            return GuestImage(
                base: "https://download.freebsd.org/releases/VM-IMAGES/15.1-RELEASE/aarch64/Latest/",
                filename: "FreeBSD-15.1-RELEASE-arm64-aarch64-BASIC-CLOUDINIT-ufs.raw.xz",
                manifest: "CHECKSUM.SHA256"
            )
        case .armbian:
            return GuestImage(
                base: "https://dl.armbian.com/uefi-arm64/",
                filename: "Armbian_26.11.3_Uefi-arm64_trixie_cloud_6.18.65_minimal.img.qcow2",
                checksum: "b6af7a10b6a78e868782be89839c5ec2710d486f1581bf8133a14072324dda44",
                path: "archive/Armbian_26.11.3_Uefi-arm64_trixie_cloud_6.18.65_minimal.img.qcow2"
            )
        case .centos:
            let image = "CentOS-Stream-GenericCloud-10-latest.aarch64.qcow2"
            return GuestImage(
                base: "https://cloud.centos.org/centos/10-stream/aarch64/images/",
                filename: image, manifest: "\(image).SHA256SUM"
            )
        case .arch, .steamFrame:
            return nil
        case .kali:
            return GuestImage(
                base: "https://kali.download/cloud-images/kali-2026.3/",
                filename: "kali-linux-2026.3-cloud-genericcloud-arm64.tar.xz",
                checksum: "99710b573bf64fb6d995fac564923c1d24881cad6a2002ea9c88f4fb48cf78af"
            )
        case .lineageOS:
            return GuestImage(
                base: "https://github.com/jqssun/android-lineage-qemu/releases/download/v2026.11.29/",
                filename: "UTM-VM-lineage-24.0-20261129-jqssun-virtio_arm64only.zip",
                checksum: "a3f70a6fb2b354fe15a18daeaaeae55617d0436c5e4a1e40b710adf51fcc2480"
            )
        }
    }
}

struct GuestImage {
    let url: URL
    let filename: String
    let manifestURL: URL?
    let checksum: String?
    let allowsImageMirrors: Bool

    init(base: String, filename: String, manifest: String, allowsImageMirrors: Bool = false) {
        let directory = URL(string: base)!
        url = directory.appending(path: filename)
        self.filename = filename
        manifestURL = directory.appending(path: manifest)
        checksum = nil
        self.allowsImageMirrors = allowsImageMirrors
    }

    init(base: String, filename: String, checksum: String, path: String? = nil) {
        url = URL(string: path ?? filename, relativeTo: URL(string: base)!)!.absoluteURL
        self.filename = filename
        manifestURL = nil
        self.checksum = checksum
        allowsImageMirrors = true
    }

    func verify(_ response: URLResponse, allowMirror: Bool = false) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", allowMirror || http.url?.host == url.host else {
            throw SetupError.message("The ARM64 image source is temporarily unavailable.")
        }
    }

    func expectedDigest() async throws -> String {
        if let checksum { return checksum }
        guard let manifestURL else { throw CocoaError(.fileReadUnknown) }
        let (manifest, response) = try await URLSession.shared.data(from: manifestURL)
        try verify(response)
        for line in String(decoding: manifest, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            let candidate: Substring?
            if fields.count == 1, manifestURL.lastPathComponent == "\(filename).sha512" {
                candidate = fields[0]
            } else if fields.count == 2, fields[1].drop(while: { $0 == "*" }) == filename {
                candidate = fields[0]
            } else if fields.count == 4, fields[1] == "(\(filename))", fields[2] == "=" {
                candidate = fields[3]
            } else {
                candidate = nil
            }
            if let candidate, candidate.count == 64 || candidate.count == 128,
               candidate.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) {
                return candidate.lowercased()
            }
        }
        throw SetupError.message("The publisher’s checksum for the ARM64 image is unavailable.")
    }
}

struct GuestDisplayMode: Equatable {
    let width: Int
    let height: Int

    init?(viewport: CGSize) {
        let shortEdge = min(viewport.width, viewport.height)
        guard shortEdge > 0 else { return nil }
        let aspect = max(viewport.width, viewport.height) / shortEdge
        let edges: (long: Int, short: Int)
        switch aspect {
        case 1.95...: edges = (1950, 900)
        case 1.65...: edges = (1920, 1080)
        case 1.37...: edges = (2670, 1878)
        default: edges = (1280, 960)
        }
        let portrait = viewport.height > viewport.width
        width = portrait ? edges.short : edges.long
        height = portrait ? edges.long : edges.short
    }
}

struct GuestDisk {
    let release: GuestRelease

    var directory: URL { URL.applicationSupportDirectory.appending(path: release.directoryName, directoryHint: .isDirectory) }
    var disk: URL { directory.appending(path: "ubuntu.img") }
    var vars: URL { directory.appending(path: "vars.fd") }
    var seed: URL { directory.appending(path: "seed.iso") }
    var userDataDisk: URL { directory.appending(path: "userdata.img") }
    private var usernameFile: URL { directory.appending(path: "username") }
    private var steamFrameResizeMarker: URL { directory.appending(path: "resize-home.pending") }
    static let desktopMedia = URL.applicationSupportDirectory.appending(path: "UbuntuDesktop.iso")
    static let pairing = URL.applicationSupportDirectory.appending(path: "DevicePairing.plist")
    static let size: UInt64 = 16 << 30
    static let steamFrameDiskSizeOptionsGiB = [32, 48, 64, 96, 128, 192, 256, 384, 512]

    var hasFiles: Bool { FileManager.default.fileExists(atPath: directory.path) }

    var isInstalled: Bool {
        let files = FileManager.default
        return files.fileExists(atPath: disk.path) && files.fileExists(atPath: vars.path)
            && (!release.hasBuiltInInterface || files.fileExists(atPath: userDataDisk.path))
    }

    var steamFrameDiskSizeBytes: UInt64? {
        var info = stat()
        guard release == .steamFrame, lstat(disk.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { return nil }
        return UInt64(info.st_size)
    }

    var steamFrameDiskResizePending: Bool {
        release == .steamFrame && FileManager.default.fileExists(atPath: steamFrameResizeMarker.path)
    }

    func clearSteamFrameDiskResizePending() throws {
        if steamFrameDiskResizePending { try FileManager.default.removeItem(at: steamFrameResizeMarker) }
    }

    // The caller detaches the stopped VM first. Reopening its disk refreshes the virtual capacity.
    @discardableResult
    func growSteamFrameDisk(toGiB sizeGiB: Int) throws -> UInt64 {
        guard release == .steamFrame && isInstalled else {
            throw SetupError.message("Install SteamOS before increasing its storage.")
        }
        guard Self.steamFrameDiskSizeOptionsGiB.contains(sizeGiB) else {
            throw SetupError.message("Choose one of the available SteamOS disk sizes.")
        }

        let size = UInt64(sizeGiB) << 30
        let fd = Darwin.open(disk.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw SetupError.message("The SteamOS disk is in use. Try again after it has stopped.")
        }

        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size >= 1024, info.st_size.isMultiple(of: 512) else {
            throw SetupError.message("The SteamOS disk is not a regular raw disk image.")
        }
        guard size >= UInt64(info.st_size) else {
            throw SetupError.message("Choose a size at least as large as the existing disk.")
        }

        var signature = [UInt8](repeating: 0, count: 8)
        let count = signature.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 512) }
        guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard count == signature.count, signature.elementsEqual("EFI PART".utf8) else {
            throw SetupError.message("The SteamOS disk does not have a valid GPT header.")
        }

        if size > UInt64(info.st_size) {
            let alreadyPending = steamFrameDiskResizePending
            try Data("resize /home\n".utf8).write(to: steamFrameResizeMarker,
                                                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // ftruncate keeps the original inode and leaves the added space sparse.
            if ftruncate(fd, off_t(size)) != 0 {
                let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                if !alreadyPending { try? clearSteamFrameDiskResizePending() }
                throw error
            }
        }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return size
    }

    var savedUsername: String? {
        if let saved = try? String(contentsOf: usernameFile, encoding: .utf8) {
            return GuestUsername.isValid(saved) ? saved : nil
        }
        return FileManager.default.fileExists(atPath: seed.path) ? release.login : nil
    }

    func saveUsername(_ username: String?) throws {
        if let username, !GuestUsername.isValid(username) { throw SetupError.message("Enter a valid username.") }
        try Data((username ?? "").utf8).write(to: usernameFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func desktopSetupCommand(
        for option: DesktopSetupOption, release: GuestRelease, completionID: UUID? = nil,
        kaliMirrorAddress: IPv4Address? = nil
    ) -> String {
        let privileged: String
        if release.isUbuntu {
            privileged = #"""
            m=$(mktemp -d) || exit;
            mount -o ro,nodev,nosuid,noexec /dev/disk/by-label/UBUNTUIOSGUI "$m" && /bin/bash "$m/setup.sh" \#(option.rawValue);
            status=$?; umount "$m" 2>/dev/null; rmdir "$m"; exit "$status"
            """#
        } else {
            let mirrorArgument = release == .kali ? kaliMirrorAddress.map { " \($0)" } ?? "" : ""
            privileged = """
            m=$(mktemp -d) || exit;
            if \(setupMediaMount(for: release)); then
                /bin/sh "$m/setup-guest.sh" \(release.rawValue) \(option.rawValue)\(mirrorArgument);
                status=$?;
                umount "$m";
            else
                echo "Lintra could not mount the desktop setup disk.";
                status=1;
            fi;
            rmdir "$m"; exit "$status"
            """
        }
        let completion = completionID.map { id in
            " ; result=$?; printf '\\nUBUNTUIOS_SETUP_\(id.uuidString)=%d\\n' \"$result\""
        } ?? ""
        return privilegedConsoleCommand(privileged, completion: completion)
    }

    static func usernameRenameCommand(for release: GuestRelease, old: String, new: String, id: UUID) -> String {
        guard GuestUsername.isValid(old), GuestUsername.isValid(new) else { return "" }
        let privileged = """
        m=$(mktemp -d) || exit;
        if \(setupMediaMount(for: release)); then
            /bin/sh "$m/rename-account.sh" queue \(old) \(new) \(id.uuidString) "$1";
            status=$?; umount "$m";
        else
            echo "Could not mount the Lintra setup disk."; status=1;
        fi;
        rmdir "$m"; exit "$status"
        """
        let completion = " || printf '\\nUBUNTUIOS_RENAME_\(id.uuidString)=1\\n'"
        return privilegedConsoleCommand(privileged, argument: #" lintra "$(tty)""#, completion: completion)
    }

    static func steamFrameDiskResizeCommand(id: UUID) -> String {
        // Steam Frame OS lacks ISO 9660 support. Read the helper from the setup disk's system area.
        let privileged = #"""
        volume=;
        for serial in /sys/class/nvme/nvme*/serial; do
            [ -r "$serial" ] && read -r media_serial < "$serial" || continue;
            [ "$media_serial" = UBUNTUIOSGUI ] || continue;
            volume=/dev/$(basename "$(dirname "$serial")")n1;
            break;
        done;
        [ -b "$volume" ] || { echo "Lintra could not find the SteamOS disk setup media."; exit 1; };
        script=$(mktemp) || exit;
        trap 'rm -f -- "$script"' EXIT;
        dd if="$volume" bs=4096 skip=2 count=6 status=none | tar -xOf - resize-steam-frame-disk.sh > "$script" &&
            [ -s "$script" ] && /bin/sh "$script"
        """#
        let completion = " ; result=$?; printf '\\nLINTRA_STEAM_DISK_\(id.uuidString)=%d\\n' \"$result\""
        return privilegedConsoleCommand(privileged, completion: completion)
    }

    private static func setupMediaMount(for release: GuestRelease) -> String {
        switch release {
        case .freebsd:
            #"mount -t cd9660 -o ro,nosuid,noexec /dev/iso9660/UBUNTUIOSGUI "$m""#
        case .armbian:
            #"mount -t iso9660 -o ro,nodev,nosuid,noexec /dev/disk/by-label/UBUNTUIOSGUI "$m""#
        default:
            #"""
            volume=/dev/disk/by-label/UBUNTUIOSGUI;
            if [ ! -b "$volume" ]; then
                for serial in /sys/class/nvme/nvme*/serial; do
                    [ "$(cat "$serial" 2>/dev/null)" = UBUNTUIOSGUI ] || continue;
                    volume=/dev/$(basename "$(dirname "$serial")")n1;
                    break;
                done;
            fi;
            mount -t iso9660 -o ro,nodev,nosuid,noexec "$volume" "$m"
            """#
        }
    }

    private static func privilegedConsoleCommand(_ privileged: String, argument: String = "", completion: String) -> String {
        func shellArgument(_ text: String) -> String {
            "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        // Keep the command on one line for the serial console.
        let rootScript = privileged.split(separator: "\n").map { line in
            line.trimmingCharacters(in: .whitespaces)
        }.joined(separator: " ")
        let command = """
        as_root() { if [ "$(id -u)" -eq 0 ]; then "$@"; elif command -v sudo >/dev/null 2>&1; then sudo "$@"; elif command -v doas >/dev/null 2>&1; then doas "$@"; else echo "Sign in as root or use an account with sudo or doas."; return 1; fi; }; as_root /bin/sh -c \(shellArgument(rootScript))\(argument)
        """
        return "/bin/sh -c " + shellArgument(command + completion)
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

    static func writeDisplayMode(_ mode: GuestDisplayMode?) throws {
        // Sector 1 of the ISO system area is reserved for the guest resize helper.
        let sectorSize = 4096
        var block = Data(count: sectorSize)
        if let mode {
            let record = Data("ubuntuios resize \(UUID().uuidString.lowercased()) \(mode.width) \(mode.height)\n".utf8)
            block.replaceSubrange(0..<record.count, with: record)
        }
        let handle = try FileHandle(forWritingTo: desktopMedia)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(sectorSize))
        try handle.write(contentsOf: block)
    }

    func install(
        username: String, password: String, status: @escaping @MainActor @Sendable (GuestInstallProgress) -> Void
    ) async throws {
        let createsAccount = !release.usesFirstBootWizard && !release.hasBuiltInInterface
        guard !createsAccount || GuestUsername.canCreate(username) else {
            throw SetupError.message("Choose a username for your regular guest account.")
        }
        guard !createsAccount || GuestPassword.isValid(password) else {
            throw SetupError.message("Choose a password with at least \(GuestPassword.minimumLength) characters and at most 72 UTF-8 bytes.")
        }
        guard let image = release.installer else {
            throw SetupError.message("Import a prepared UEFI ARM64 disk for \(release.name).")
        }
        let expected = try await image.expectedDigest()
        let (download, response) = try await downloadImage(from: image.url, status: status)
        defer { try? FileManager.default.removeItem(at: download) }
        try image.verify(response, allowMirror: image.allowsImageMirrors)
        await status(.verifying)
        let source = try FileHandle(forReadingFrom: download)
        defer { try? source.close() }
        var sha256 = SHA256()
        var sha512 = SHA512()
        while let bytes = try source.read(upToCount: 1 << 20), !bytes.isEmpty {
            try Task.checkCancellation()
            if expected.count == 64 { sha256.update(data: bytes) }
            else { sha512.update(data: bytes) }
        }
        let digest = expected.count == 64 ? Array(sha256.finalize()) : Array(sha512.finalize())
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw SetupError.message("The download did not match the publisher’s checksum. Try again.")
        }

        await status(.preparing)
        try withStaging { stage in
            let output = stage.appending(path: "ubuntu.img")
            if release.hasBuiltInInterface {
                try extractLineageDisks(from: download, in: stage)
            } else if release == .kali {
                try checkDiskResult(ubuntu_unpack_sparse_tar_xz(download.path, output.path))
                try verifyGPT(output)
            } else if image.filename.hasSuffix(".raw.xz") {
                try checkDiskResult(ubuntu_unpack_xz(download.path, output.path, Self.size))
                try verifyGPT(output)
            } else {
                try checkDiskResult(ubuntu_expand_image(download.path, output.path, Self.size))
            }
            if createsAccount {
                try writeSeed(username: username, password: password, to: stage.appending(path: "seed.iso"))
                try Data(username.utf8).write(to: stage.appending(path: "username"),
                                              options: .completeFileProtectionUntilFirstUserAuthentication)
            }
        }
    }

    private func downloadImage(
        from url: URL, status: @escaping @MainActor @Sendable (GuestInstallProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        let (tasks, continuation) = AsyncStream<URLSessionTask>.makeStream()
        let observer = GuestDownloadTaskObserver(tasks: continuation)
        let session = URLSession(configuration: .default, delegate: observer, delegateQueue: nil)
        defer {
            continuation.finish()
            session.finishTasksAndInvalidate()
        }
        async let _: Void = Self.reportDownloadProgress(tasks, status: status)
        return try await session.download(from: url)
    }

    private static func reportDownloadProgress(
        _ tasks: AsyncStream<URLSessionTask>, status: @MainActor @Sendable (GuestInstallProgress) -> Void
    ) async {
        for await task in tasks {
            var previousPercent: Int?
            while !Task.isCancelled && (task.state == .running || task.state == .suspended) {
                let expected = task.countOfBytesExpectedToReceive
                if expected > 0 {
                    let fraction = Double(task.countOfBytesReceived) / Double(expected)
                    let percent = Int(min(1, max(0, fraction)) * 100)
                    if percent != previousPercent {
                        previousPercent = percent
                        await status(.downloading(percent: percent))
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func extractLineageDisks(from download: URL, in stage: URL) throws {
        let archive = try Archive(url: download, accessMode: .read)
        let sourceFolder = "LineageOS_on_arm64.utm/Data"
        for (source, filename, sizeLimit) in [
            ("vda.qcow2", "ubuntu.img", UInt64(3) << 30),
            ("vdb.qcow2", "userdata.img", UInt64(1) << 20)
        ] {
            try Task.checkCancellation()
            guard let entry = archive["\(sourceFolder)/\(source)"], entry.type == .file,
                  entry.uncompressedSize > 0, entry.uncompressedSize <= sizeLimit else {
                throw SetupError.message("The LineageOS download has a missing or invalid disk.")
            }
            let temporary = stage.appending(path: source)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let out = try FileHandle(forWritingTo: temporary)
            defer { try? out.close() }
            let crc = try archive.extract(entry, bufferSize: 256 << 10) { bytes in
                try Task.checkCancellation()
                try out.write(contentsOf: bytes)
            }
            guard crc == entry.checksum else {
                throw SetupError.message("An extracted LineageOS disk failed its integrity check.")
            }
            let output = stage.appending(path: filename)
            try checkDiskResult(ubuntu_expand_image(temporary.path, output.path, 0))
            if filename == "ubuntu.img" { try verifyGPT(output) }
        }
    }

    private func writeSeed(username: String, password: String, to destination: URL) throws {
        guard let template = Bundle.main.url(forResource: "Seed", withExtension: "iso") else {
            throw SetupError.message("The initial setup disk is missing from this build.")
        }
        let passwordMarker = Data(("UBUNTUIOS_PASSWORD_HASH_" + String(repeating: "X", count: 82)).utf8)
        let hashedPassword = Data(GuestPassword.hash(password).utf8)
        var seedImage = try Data(contentsOf: template)
        guard let range = seedImage.range(of: passwordMarker), hashedPassword.count == passwordMarker.count else {
            throw SetupError.message("The initial setup disk could not be prepared.")
        }
        seedImage.replaceSubrange(range, with: hashedPassword)

        let userMarker = Data("'UBUNTUIOS_LOGIN_USER'".utf8)
        let quotedName = Data("'\(username)'".padding(toLength: userMarker.count, withPad: " ", startingAt: 0).utf8)
        var replacements = 0
        while let range = seedImage.range(of: userMarker) {
            seedImage.replaceSubrange(range, with: quotedName)
            replacements += 1
        }
        guard replacements == 2 else {
            throw SetupError.message("The initial setup disk has an invalid account template.")
        }
        let extraConfiguration: String
        switch release {
        case .freebsd:
            extraConfiguration = """
                - name: root
                  type: hash
                  password: '\(String(decoding: hashedPassword, as: UTF8.self))'
            #
            """
        case .kali:
            extraConfiguration = """
            bootcmd:
              - [rm, -f, /etc/systemd/system/getty@tty1.service.d/autologin.conf, /etc/systemd/system/serial-getty@.service.d/autologin.conf]
              - [passwd, -l, root]
              - [systemctl, daemon-reload]
            #
            """
        default:
            extraConfiguration = ""
        }
        if !extraConfiguration.isEmpty {
            let adminMarker = Data(("# UBUNTUIOS_ADMIN_SETUP_" + String(repeating: "X", count: 420)).utf8)
            guard let range = seedImage.range(of: adminMarker), extraConfiguration.utf8.count <= adminMarker.count else {
                throw SetupError.message("The initial setup disk could not be prepared.")
            }
            let padded = extraConfiguration.padding(toLength: adminMarker.count, withPad: " ", startingAt: 0)
            seedImage.replaceSubrange(range, with: padded.utf8)
        }
        try seedImage.write(to: destination, options: .completeFileProtectionUntilFirstUserAuthentication)
    }

    private func checkDiskResult(_ code: Int32) throws {
        guard code == 0 else {
            let description = String(cString: strerror(code))
            throw SetupError.message("The \(release.name) disk could not be prepared. \(description)")
        }
    }

    func importDisk(_ picked: URL) throws {
        guard !release.hasBuiltInInterface else {
            throw SetupError.message("Install LineageOS from its guest card to prepare both disks.")
        }
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        try withStaging { stage in
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(readingItemAt: picked, options: .withoutChanges, error: &coordinationError) { source in
                result = Result {
                    let input = try FileHandle(forReadingFrom: source)
                    defer { try? input.close() }
                    let output = stage.appending(path: "ubuntu.img")
                    if try input.read(upToCount: 4) == Data([0x51, 0x46, 0x49, 0xfb]) {
                        try checkDiskResult(ubuntu_expand_image(source.path, output.path, 0))
                        try verifyGPT(output)
                    } else {
                        try verifyGPT(source)
                        try FileManager.default.copyItem(at: source, to: output)
                    }
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            try result.get()
        }
    }

    private func verifyGPT(_ url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        try input.seek(toOffset: 512)
        guard try input.read(upToCount: 8) == Data("EFI PART".utf8) else {
            throw SetupError.message("Choose a bootable UEFI ARM64 raw or QCOW2 disk with a GPT partition table.")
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

    private func withStaging(_ prepare: (URL) throws -> Void) throws {
        try Task.checkCancellation()
        let files = FileManager.default
        guard !hasFiles else {
            throw SetupError.message("This guest already has a disk.")
        }
        var stage = directory.deletingLastPathComponent().appending(path: ".lintra-\(UUID())", directoryHint: .isDirectory)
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
