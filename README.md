<p align="center">
  <img src="Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Ubuntu iOS app icon" width="104">
</p>

<h1 align="center">Ubuntu iOS</h1>

<p align="center"><strong>Ubuntu ARM64 on your iPhone or iPad.</strong></p>

<p align="center">
  Run Ubuntu 24.04 LTS in a local virtual machine with a full-screen terminal and a choice of Xfce or Ubuntu Desktop (GNOME).<br>
  Both modes use the same Ubuntu disk, files, and account.
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#credits">Credits</a> ·
  <a href="#license">License</a>
</p>

<p align="center">
  <img src="docs/images/iphone-setup.png" alt="Ubuntu iOS on iPhone with Install Ubuntu and Developer Connection controls" width="189">
  <img src="docs/images/iphone-console.png" alt="Edge-to-edge Ubuntu ARM64 shell on iPhone with floating controls" width="189">
  <img src="docs/images/duo-console.png" alt="iPhone Duo split with the Ubuntu console on top and the keyboard below" width="282">
</p>

<p align="center"><sub>Install Ubuntu · Open the full-screen console · Work above the fold on iPhone Duo</sub></p>

## Ubuntu on device

- **Install from Canonical.** Ubuntu iOS downloads the Ubuntu Server ARM64 cloud image, verifies its SHA-256 checksum, and prepares a 16 GiB sparse NVMe disk. You can also import a prepared, UEFI-bootable raw ARM64 disk.
- **Keep your work between boots.** Your disk and UEFI settings stay in the app’s local container. The guest uses VirtIO networking with user-mode NAT.
- **Work in a full-screen terminal.** The console fills the display. **Keyboard** and **Ubuntu Options** float at the lower right. The Cast-inspired keyboard includes Ctrl, Alt, arrows, shell shortcuts, and an Fn row. Typing returns you to the latest output. You can switch to the iOS keyboard from the panel. On a half-open iPhone Duo in portrait, the console stays above the fold and a taller keyboard and terminal shortcuts fill the lower half.
- **Start an Ubuntu desktop.** Choose lightweight Xfce or Ubuntu Desktop with GNOME. The graphical session fills the available display with the whole framebuffer. Tap to click, drag to move or select, press and hold for right-click, and use two fingers to scroll.
- **Enable JIT on the device.** On iOS 27 or later, pair from Developer Mode with a PIN. On iOS 26, import an existing pairing record.

<p align="center">
  <img src="docs/images/ipad-console.png" alt="Ubuntu terminal on an iPad in landscape with its keyboard centered at the bottom" width="760">
</p>
<p align="center"><sub>Ubuntu console and full keyboard on iPad in landscape</sub></p>

The screenshots show Ubuntu iOS in iOS Simulator. The console displays output from a verified ARM64 guest session, and the Duo screenshot uses simulated half-open posture. Ubuntu boot, login, and shell command execution were also verified on a physical iPhone Duo using debugger-assisted JIT.

## Quick start

Use an ARM64 iPhone or iPad running iOS or iPadOS 26 or later. Install a development-signed build and enable **Developer Mode**.

1. Open **Ubuntu iOS → Install Ubuntu** and choose a password of at least four characters for the `ubuntu` user. Allow the download and disk preparation to finish.
2. In **Developer Connection**, pair the device and enable JIT.
   - **iOS 27 or later.** On Wi-Fi, tap **Pair This Device** and allow Local Network access. In **Settings → Privacy & Security → Developer Mode**, tap **Pair with Ubuntu iOS** and enter the PIN shown by the app. Return to Ubuntu iOS and approve the VPN configuration when prompted.
   - **iOS 26 or an existing pairing record.** Tap **Pairing Record**, select the record for this device, and tap **Enable JIT** if needed.
   - **External VPN build.** Tap **Connect LocalDevVPN**, then return to Ubuntu iOS.
3. Tap **Start Ubuntu**, open the keyboard, and sign in as `ubuntu` with the password you chose. First boot can take longer while cloud-init prepares the guest. Shut down with **Ubuntu Options → Shut Down Ubuntu** or `sudo poweroff`. **Back to Ubuntu iOS** returns to the launcher while the VM keeps running.

### Start Ubuntu Desktop

1. With Ubuntu stopped, tap **Start Ubuntu Desktop**. On first launch, tap **Open Setup Console** and sign in to Ubuntu.
2. Tap **Install Desktop** and choose **Xfce** or **Ubuntu Desktop (GNOME)**. GNOME installs Canonical's `ubuntu-desktop-minimal` packages on the same disk and uses software rendering. Keep the app open and connected while Ubuntu downloads and installs the packages. Enter your Ubuntu password if `sudo` prompts for it.
3. Sign in at the graphical login with the same Ubuntu account. On a half-open iPhone Duo, the desktop sits above the hinge, with the keyboard and trackpad below. Slide on the trackpad to move the pointer, tap to click, and use two fingers to right-click or scroll. To drag, tap once, then quickly touch again and slide. The floating **Desktop Options** menu includes the iOS keyboard and the serial console.

Future desktop boots go straight to the graphical login. To add the other environment, open **Desktop Options → Install Desktop Environment**. When both are installed, sign out and choose **Ubuntu on Xorg** or **Xfce Session** from the login screen's session menu. **Start Ubuntu** boots to the terminal. Both environments and your files stay on the same disk.

The display scales the guest framebuffer to fill the screen, including in portrait. GNOME's guest screen lock is disabled with the shared LightDM login.

<p align="center">
  <img src="docs/images/ubuntu-desktop.png" alt="Xfce desktop running in the Ubuntu iOS ARM64 virtual machine" width="640">
</p>
<p align="center"><sub>Xfce running on Ubuntu 24.04 LTS in the project's macOS VM test runner</sub></p>

## Build from source

Build on Apple Silicon with Xcode 27.1 or later. Homebrew supplies the build tools.

```sh
brew install xcodegen qemu pkgconf meson ninja python
./scripts/build.sh
```

The build stages EDK2 firmware, prepares the pinned iOS dependencies, and generates the Xcode projects. To produce a signed IPA, pass your Apple development team and a bundle identifier that it can provision.

```sh
UBUNTUIOS_TEAM=YOUR_TEAM_ID UBUNTUIOS_BUNDLE_ID=your.bundle.id ./scripts/build.sh
```

| Build | Output | Developer connection |
| --- | --- | --- |
| Default | `build/ubuntuiOS.ipa` | Built-in VPN. The signing team needs the Network Extensions capability. |
| `UBUNTUIOS_VPN_MODE=external` | `build/ubuntuiOSExternalVPN.ipa` | Connects through the separate LocalDevVPN app. |

The script produces an unsigned Xcode build when a team ID is omitted. Keep the bundled ExtensionKit JIT helper when signing.

For an Xcode install, open `ubuntuiOSLocal.xcodeproj` for the built-in VPN or `ubuntuiOS.xcodeproj` for the external VPN. Select the `ubuntuiOS` scheme and your device, then press **⌘R**. The shared Run scheme leaves **Debug executable** off so **Enable JIT** can use the app's developer connection. Keep that setting off when starting Ubuntu.

### Verify the engine and keyboard

```sh
make test-core test-terminal
```

To boot a prepared raw ARM64 disk with the macOS test runner, install `libslirp` with Homebrew and run `make build/winvm`. The runner’s `--help` lists the firmware, disk, and serial options.

## Credits

### VM and interface

| Project | Contribution | Source |
| --- | --- | --- |
| **WindowsiOS** by Ammaar Reshi and contributors | The ARM64 VM and virtual hardware Ubuntu iOS adapts, including UEFI, ACPI, NVMe, and the Windows 11 Local setup that informed on-device pairing. | [WindowsiOS](https://github.com/ammaarreshi/WindowsiOS) |
| **Henge / HengeVM** by Levii and contributors | The foundational ARM64 dynamic translator, software MMU, and iOS JIT integration. | [Henge](https://github.com/Leviidev/Henge) · [Community work in PR #7](https://github.com/Leviidev/Henge/pull/7) |
| **Husk** by Levii and contributors | Upstream work on JIT, on-device pairing, and iOS dependency builds. | [Husk](https://github.com/Leviidev/Husk) |
| **Vehla for iOS and Cast** | The design reference for the Liquid Glass interface, keyboard, and hinge-aware layout. | [Vehla](https://vehla.app/) |
| **LinuxRunner, iSH, and ios-linuxkit** | Earlier Linux-on-iOS projects credited in the WindowsiOS lineage. | [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner) · [iSH](https://github.com/ish-app/ish) · [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit) |

### Pairing, firmware, and guest

| Project | Contribution | Source |
| --- | --- | --- |
| **StikDebug and StikJIT** | The on-device debugger workflow and the StikJIT framework used by the bundled JIT helper. | [StikDebug](https://github.com/StikDebug/StikDebug) · [StikJIT 2.0.1](https://github.com/StikDebug/StikJIT/releases/tag/2.0.1) |
| **idevice** by Jackson Coxson and contributors | The remote-pairing protocol implementation. | [idevice](https://github.com/jkcoxson/idevice) · [Bundled notice](Resources/idevice-LICENSE.txt) |
| **LocalDevVPN / StosVPN** by the SideStore Team, with work by Stossy11 and Magesh K | Ubuntu iOS uses LocalDevVPN code for its optional embedded packet tunnel. The external build connects through LocalDevVPN. | [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) · [Source fork](https://github.com/seomin0610/LocalDevVPN) · [Bundled license](Tunnel/LocalDevVPN-LICENSE.txt) |
| **Canonical Ubuntu and cloud-init** | The Ubuntu Server 24.04 LTS ARM64 guest image and NoCloud first-boot account setup. | [Ubuntu cloud images](https://cloud-images.ubuntu.com/releases/noble/release/) · [cloud-init NoCloud](https://docs.cloud-init.io/en/latest/reference/datasources/nocloud.html) |
| **Xfce, GNOME, LightDM, and X.Org** | The guest desktop environments, shared graphical login, and framebuffer display. Ubuntu installs them from its package repositories. | [Xfce](https://xfce.org/) · [Ubuntu Desktop Minimal](https://packages.ubuntu.com/noble-updates/arm64/ubuntu-desktop-minimal) · [LightDM](https://github.com/canonical/lightdm) · [X.Org framebuffer driver](https://packages.ubuntu.com/noble/xserver-xorg-video-fbdev) |
| **TianoCore EDK2 and QEMU** | ArmVirt UEFI firmware staged from the QEMU distribution at build time and format documentation used for image conversion. | [EDK2 ArmVirtPkg](https://github.com/tianocore/edk2/tree/master/ArmVirtPkg) · [QEMU QCOW2 specification](https://www.qemu.org/docs/master/interop/qcow2.html) |
| **libslirp, GLib, proxy-libintl, libffi, PCRE2, and zlib** | User-mode networking, its supporting libraries, and compressed QCOW2 cluster decoding. | [libslirp release mirror](https://github.com/utmapp/libslirp/releases/tag/v4.9.1-release-mirror) · [GLib](https://docs.gtk.org/glib/) · [proxy-libintl](https://github.com/frida/proxy-libintl) · [libffi](https://github.com/libffi/libffi) · [PCRE2](https://github.com/PCRE2Project/pcre2) · [zlib](https://zlib.net/) |

The build uses Xcode, Homebrew, XcodeGen, Meson, Ninja, pkgconf, and Python. The Home Screen icon is derived from the project’s original artwork. [App artwork](app_icon.png) [Xcode](https://developer.apple.com/xcode/) · [Homebrew](https://brew.sh/) · [XcodeGen](https://github.com/yonaskolb/XcodeGen) · [Meson](https://mesonbuild.com/) · [Ninja](https://ninja-build.org/) · [pkgconf](https://github.com/pkgconf/pkgconf) · [Python](https://www.python.org/)

## License

Ubuntu iOS project code is licensed under the **GNU General Public License, version 2 or later** (`GPL-2.0-or-later`). GPLv3 is among the versions permitted by that grant for code covered by it. Third-party components carry their respective licenses and notices. [Project license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [GPL-2.0-or-later reference](https://spdx.org/licenses/GPL-2.0-or-later.html)
