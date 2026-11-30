# ubuntuiOS

ubuntuiOS runs Ubuntu Server 24.04 LTS ARM64 as a local virtual machine on iPhone and iPad. It has its own iOS app and bundle identifier. The interface follows Vehla’s large titles, Liquid Glass cards and grouped settings. The guest runs on the ARM64 JIT engine adapted from WindowsiOS and Henge.

## Install Ubuntu

1. Install the development-signed app on an ARM64 iPhone or iPad with iOS 26 or later and Developer Mode enabled.
2. Open **ubuntuiOS**, tap **Install Ubuntu**, and choose a passphrase for the `ubuntu` user. The app downloads Canonical’s ARM64 image, checks its SHA-256 digest, and prepares a 16 GiB sparse NVMe disk. You can also import an existing UEFI-bootable raw ARM64 Ubuntu disk with its own login.
3. In **Developer Connection**, import this device’s pairing record and connect LocalDevVPN. Tap **Enable JIT** after returning to the app. An existing debugger attachment that supports this app’s JIT handshake can also be used.
4. Tap **Start Ubuntu**. Open the console keyboard, then sign in as `ubuntu` with the passphrase you chose. First boot can take longer while cloud-init prepares the guest. Use **Power → Shut Down** or `sudo poweroff` to shut the VM down cleanly.

The guest has a text console and user-mode NAT networking. The disk and UEFI settings stay in the app’s local container between boots. The console supports command-line input and scrollback. Full-screen terminal applications, a graphical desktop, and guest USB input are outside this build’s current scope.

## Build

An Apple Silicon Mac with Xcode 26 or later is required. Install the build tools with Homebrew:

```sh
brew install xcodegen qemu pkgconf meson ninja python
./scripts/build.sh
```

The build prepares the open-source EDK2 firmware, builds the iOS static dependencies and VM library, fetches the pinned StikJIT release, and generates the Xcode project. Without a development team it produces a compile-verified unsigned app. To build a device IPA, use your development team and a bundle identifier it can provision:

```sh
UBUNTUIOS_TEAM=YOUR_TEAM_ID UBUNTUIOS_BUNDLE_ID=your.bundle.id ./scripts/build.sh
```

The device IPA is written to `build/ubuntuiOS.ipa`. Keep the bundled ExtensionKit JIT helper when signing. The Git working tree excludes generated builds, downloaded dependencies, firmware binaries, guest images and signing material.

## Verify

```sh
make test-core
```

On macOS the same engine can boot a prepared raw ARM64 disk for debugging. Build it with `brew install libslirp && make build/winvm`. Run `build/winvm --help` for the serial console and disk options. The macOS host is a verification tool for the engine. The iOS app is the product.

## Credits

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [LICENSE](LICENSE). Canonical provides the [Ubuntu cloud image](https://cloud-images.ubuntu.com/releases/noble/release/) downloaded at setup.
