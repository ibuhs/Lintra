# ubuntuiOS

ubuntuiOS runs Ubuntu Server 24.04 LTS ARM64 as a local virtual machine on iPhone and iPad. It has its own iOS app and bundle identifier. The interface follows Vehla’s large titles, Liquid Glass cards and grouped settings. The guest runs on the ARM64 JIT engine adapted from WindowsiOS and Henge.

## Install Ubuntu

1. Install the development-signed app on an ARM64 iPhone or iPad with iOS 26 or later and Developer Mode enabled.
2. Open **ubuntuiOS**, tap **Install Ubuntu**, and choose a password of at least four characters for the `ubuntu` user. The app downloads Canonical’s ARM64 image, checks its SHA-256 digest, and prepares a 16 GiB sparse NVMe disk. You can also import an existing UEFI-bootable raw ARM64 Ubuntu disk with its own login.
3. On iOS 27 or later, connect to Wi-Fi and tap **Developer Connection → Pair This Device**. Allow Local Network access. Open **Settings → Privacy & Security → Developer Mode → Pair with ubuntuiOS** and enter the PIN shown by ubuntuiOS. Return to the app and approve the first VPN setup. ubuntuiOS saves the pairing record on this device and enables JIT when you return.
4. If you’re using iOS 26 or already have a pairing file, choose **Pairing Record** and import a record for this device. The app can also use a debugger attachment that supports its JIT handshake.
5. Tap **Start Ubuntu**. Open the console keyboard, then sign in as `ubuntu` with the passphrase you chose. First boot can take longer while cloud-init prepares the guest. Use **Power → Shut Down** or `sudo poweroff` to shut the VM down cleanly.

The guest has a text console and user-mode NAT networking. The disk and UEFI settings stay in the app’s local container between boots. The console supports command-line input and scrollback. Tap **Keyboard** for a Cast-style terminal keyboard with modifiers, a function row, and shell shortcuts. On a half-open iPhone Duo in portrait, the terminal stays above the fold and the keyboard opens below it. The keyboard panel also offers the iOS keyboard for other input methods. Full-screen terminal applications, a graphical desktop, and guest USB input are outside this build’s current scope.

## Build

An Apple Silicon Mac with Xcode 27.1 or later is required. Install the build tools with Homebrew:

```sh
brew install xcodegen qemu pkgconf meson ninja python
./scripts/build.sh
```

The build prepares the EDK2 firmware, builds the iOS static dependencies and VM library, fetches the pinned StikJIT and idevice dependencies, and generates the Xcode projects. Without a development team it produces a compile-verified unsigned app. To build a device IPA, use your development team and a bundle identifier it can provision:

```sh
UBUNTUIOS_TEAM=YOUR_TEAM_ID UBUNTUIOS_BUNDLE_ID=your.bundle.id ./scripts/build.sh
```

The device IPA is written to `build/ubuntuiOS.ipa`. The default build includes the local VPN packet tunnel and requires a development team with the Network Extensions capability. If your team cannot provision the extension, set `UBUNTUIOS_VPN_MODE=external`. That build writes `build/ubuntuiOSExternalVPN.ipa` and uses the **Connect LocalDevVPN** button. Keep the bundled ExtensionKit JIT helper when signing. The Git working tree excludes generated builds, downloaded dependencies, firmware binaries, guest images and signing material.

## Verify

```sh
make test-core test-terminal
```

On macOS the same engine can boot a prepared raw ARM64 disk for debugging. Build it with `brew install libslirp && make build/winvm`. Run `build/winvm --help` for the serial console and disk options. The macOS host is a verification tool for the engine. The iOS app is the product.

## Credits

The embedded tunnel uses code from [LocalDevVPN](https://github.com/seomin0610/LocalDevVPN) by the SideStore Team, with contributions from Stossy11 and Magesh K. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [LICENSE](LICENSE). The Home Screen icon is derived from the supplied `app_icon.png`. Canonical provides the [Ubuntu cloud image](https://cloud-images.ubuntu.com/releases/noble/release/) downloaded at setup.
