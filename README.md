<p align="center">
  <img src="Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Lintra app icon" width="104">
</p>

<h1 align="center">Lintra</h1>

<p align="center"><strong>Run ARM64 Linux, FreeBSD, and LineageOS guests locally on iPhone and iPad.</strong></p>

<p align="center">
  Open an ARM64 console or desktop from the same guest disk.<br>
  On iPhone Duo, the desktop sits above the hinge and the keyboard and trackpad sit below.
</p>

<p align="center">
  Pinch to zoom the guest desktop and control it with touch or Apple Pencil.<br>
  Share files and clipboard text between your device and the VM.
</p>

<p align="center">
  <strong><a href="https://github.com/ibuhs/Lintra/releases">Downloads</a></strong> ·
  <a href="https://discord.gg/Y5zKSrMETU">Discord</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#arm64-guests">Guests</a> ·
  <a href="docs/steam-frame/README.md">SteamOS setup</a> ·
  <a href="#files-and-clipboard">Files &amp; clipboard</a> ·
  <a href="#roadmap">Roadmap</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="#credits">Credits</a>
</p>

## Screenshots

<table>
  <tr>
    <td align="center" valign="top" width="62%">
      <a href="docs/images/lintra-duo-laptop.webp"><img src="docs/images/lintra-duo-laptop.webp" alt="Ubuntu Desktop running on a physical iPhone Duo, with Lintra’s keyboard and trackpad below the fold" width="330"></a>
      <br><strong>iPhone Duo in laptop mode</strong>
    </td>
    <td align="center" valign="top" width="38%">
      <a href="docs/images/lintra-desktop-portrait.png"><img src="docs/images/lintra-desktop-portrait.png" alt="Lintra in portrait with an Ubuntu terminal window, keyboard, and RAM and thermal overlay" width="202"></a>
      <br><strong>Ubuntu Desktop in portrait</strong>
    </td>
  </tr>
</table>

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <a href="docs/images/lintra-cards-home.webp"><img src="docs/images/lintra-cards-home.webp" alt="Lintra Cards home screen showing distro filters, search, and installed Ubuntu, Debian, and Fedora guests" width="330"></a>
      <br><strong>Cards home screen</strong>
    </td>
    <td align="center" valign="top" width="50%">
      <a href="docs/images/lintra-cards-more-guests.webp"><img src="docs/images/lintra-cards-more-guests.webp" alt="Lintra guest cards for Armbian, CentOS Stream, Arch Linux ARM, Kali Linux, and LineageOS" width="330"></a>
      <br><strong>More ARM64 guests</strong>
    </td>
  </tr>
</table>

The first photo shows Ubuntu Desktop on a physical iPhone Duo. Select any image to view it at full size.

### SteamOS on iPhone Duo

<table>
  <tr>
    <td align="center" valign="top">
      <a href="docs/images/steamos-duo-laptop.webp"><img src="docs/images/steamos-duo-laptop.webp" alt="SteamOS KDE Plasma on a half-folded iPhone Duo with Lintra’s keyboard and trackpad below the hinge" width="260"></a>
      <br><strong>KDE Plasma in laptop mode</strong>
    </td>
    <td align="center" valign="top">
      <a href="docs/images/steamos-duo-controller.webp"><img src="docs/images/steamos-duo-controller.webp" alt="Steam Big Picture on an unfolded iPhone Duo mounted in a game controller" width="260"></a>
      <br><strong>Big Picture with a controller</strong>
      <br><br>
      <a href="docs/images/steamos-big-picture.webp"><img src="docs/images/steamos-big-picture.webp" alt="Steam Big Picture showing the recent games row and Lintra’s RAM and thermal overlay" width="260"></a>
      <br><strong>Steam Big Picture</strong>
    </td>
  </tr>
</table>

[SteamOS setup guide](docs/steam-frame/README.md)

<details>
<summary>Earlier console and desktop captures</summary>

[Guest setup on iPhone](docs/images/iphone-setup.png) · [iPhone console](docs/images/iphone-console.png) · [iPad console](docs/images/ipad-console.png) · [Duo console layout](docs/images/duo-console.png) · [Ubuntu Xfce](docs/images/ubuntu-desktop.png)

These earlier captures come from iOS Simulator and the macOS VM test runner.

</details>

## What you can do

- Download or import ARM64 guests and switch between a full-screen console and a desktop. Use each guest’s **⋯** menu to manage its account or delete its VM.
- Half-fold iPhone Duo in portrait for a display above the hinge and a keyboard and trackpad below. Pair a Bluetooth gamepad in iOS or iPadOS to use it in a guest.
- Pinch to zoom up to 4× and drag to pan. Ubuntu can also resize its guest display when you rotate the device after [desktop setup](#set-up-a-desktop).
- Transfer files or paste text from iOS into a guest. [Files and clipboard](#files-and-clipboard)
- Monitor Lintra’s memory footprint and the device’s thermal state. Change **Settings → VM Memory** with the guest stopped, then reopen Lintra to apply it.

## ARM64 guests

| Guest | Image or setup | Desktop |
| --- | --- | --- |
| **SteamOS** (experimental) | Prepare and import a disk from Valve’s Steam Frame recovery archive. [SteamOS setup](docs/steam-frame/README.md) | KDE Plasma on X11 |
| **Ubuntu 24.04 LTS** | Official server cloud image. [Ubuntu 24.04](https://cloud-images.ubuntu.com/releases/noble/release/) | GNOME on Xorg or Xfce |
| **Ubuntu 26.04 LTS** | Official server cloud image. [Ubuntu 26.04](https://cloud-images.ubuntu.com/releases/resolute/release/) | GNOME on Wayland |
| **Debian 13** | Generic ARM64 cloud image. [Debian](https://cloud.debian.org/images/cloud/trixie/20261123-2671/) | Xfce |
| **Fedora 45** | Fedora Cloud Base ARM64. [Fedora](https://fedoraproject.org/cloud/download/) | Xfce |
| **Alpine Linux 3.24** | ARM64 cloud-init image. [Alpine Linux](https://www.alpinelinux.org/cloud/) | Xfce |
| **FreeBSD 15.1** | ARM64 UFS cloud-init image. [FreeBSD](https://download.freebsd.org/releases/VM-IMAGES/15.1-RELEASE/aarch64/Latest/) | Xfce on the EFI framebuffer |
| **Armbian 26.11** | UEFI ARM64 image based on Debian. [Armbian](https://armbian.com/boards/uefi-arm64) | Xfce |
| **CentOS Stream 10** | GenericCloud ARM64. [CentOS Stream](https://cloud.centos.org/centos/10-stream/aarch64/images/) | GNOME on Wayland |
| **Arch Linux ARM** | Import a prepared disk built from the generic AArch64 filesystem. [Arch Linux ARM](https://archlinuxarm.org/platforms/armv8/generic) | Xfce |
| **Kali Linux™** | Kali 2026.3 Generic Cloud ARM64. [Kali Cloud images](https://www.kali.org/get-kali/#kali-cloud) | Xfce on the EFI framebuffer |
| **LineageOS 24.0** (experimental) | In-app download of the ARM64 VirtIO VM bundle. [LineageOS QEMU build](https://github.com/jqssun/android-lineage-qemu/releases/tag/v2026.11.29) | Android interface |

Lintra verifies publisher checksums for its in-app downloads. Disk import accepts a UEFI-bootable ARM64 raw or standalone QCOW2 disk with a GPT partition table and a serial console.

## Getting started

You’ll need a development-signed build, an ARM64 iPhone or iPad on iOS or iPadOS 26 or later, and **Developer Mode** enabled. [Build from source](#build-from-source)

For the SideStore IPA, follow the [StikDebug setup](#build-unsigned-release-ipas) for the developer connection in step 1.

1. **Connect the developer session.** Open **Settings → Developer Connection** in Lintra. On iOS or iPadOS 27 or later, connect to Wi-Fi and tap **Pair This Device**. Allow Local Network access, then enter Lintra’s PIN in **Settings → Privacy & Security → Developer Mode → Pair with Lintra**. On version 26, use **Pairing Record** to import an existing record for the device. Approve the VPN configuration or connect LocalDevVPN. Lintra uses the saved pairing to enable JIT when you reopen the app. Use **Enable JIT** to retry if needed.
2. **Add a guest.** Find its card by searching or filtering the home screen. Tap **Install** to download an image or choose **⋯ → Import a Prepared Disk** where available. During cloud-image setup, choose a username and a password of at least four characters. Armbian and LineageOS handle setup on first boot. Imported disks use the accounts already on the disk.
3. **Start the guest.** Tap **Start** for a console or **Desktop** for the graphical session. Lintra enters a saved console username at the login prompt. Enter that account’s password. The first boot may take longer while the guest prepares its disk and account.
4. **End the session.** Use **Guest Options → Shut Down Guest** or the guest’s own shutdown command. **Back to Lintra** takes you to the launcher while the guest continues running.

Choose **⋯ → Console Username** on a guest card to set or turn off autofill. To change the account inside the guest, use **Rename Guest Account** with administrator access. For a new password, sign in to that account and choose **Guest Options → Change Guest Password**.

To remove a VM, shut it down and choose **⋯ → Delete VM** on its card. Confirming erases the VM and all files stored inside it.

For **LineageOS**, tap **Install** on its card to download the 1.1 GB bundle. Lintra verifies the archive and prepares the system and user-data disks. Tap **Start** to open Android. Allow several minutes for the first boot while Android initializes its storage and apps.

In a LineageOS session, open **… → Share Camera** or **… → Share Microphone** and allow the corresponding iOS permission. The rear camera appears as an external webcam to compatible Android apps. Android may also ask for camera or microphone permission inside the guest. Sharing stops when you leave the session or background Lintra.

### Set up a desktop

1. With the guest stopped, tap **Desktop → Open Setup Console** and sign in.
2. Choose **Install Xfce** or **Install GNOME** and follow the administrator prompt. Keep Lintra open and connected while the guest downloads packages.
3. Sign in on the graphical display. Later desktop boots go directly to that login screen.

<details>
<summary>Guest-specific setup and display options</summary>

- **Armbian.** Complete the first-boot wizard on the guest display. From the guest shell, use **Desktop Options → Enter Xfce Setup Command** and press Return. [Armbian first-boot setup](https://docs.armbian.com/getting-started/first-boot-and-login/)
- **FreeBSD.** For an in-app install, use `root` and the password you chose to run desktop setup. Use your regular guest account at the graphical login.
- **Arch Linux ARM.** Use an administrator shell for **Install Xfce**. For the prepared Lintra disk, sign in as `alarm`, run `su -`, and enter the root password before starting setup. Sign in to Xfce with your regular Arch account.
- **Kali Linux.** Sign in with the account created during installation and choose **Install Xfce**. If the virtual adapter is down, setup brings it up. If Kali can’t resolve its package mirror, Lintra can use the phone’s DNS result during installation.
- **Ubuntu 24.04.** Choose Xfce or GNOME on Xorg. You can install the other environment later through **Desktop Options → Desktop Setup** and choose the session at login.
- **Ubuntu display and apps.** Use **Desktop Options → Update Display Modes** to refresh the guest’s resolution choices. Choose **Set Up Display Resizing** to enable rotation-aware resizing. For an existing desktop, **Install App Store** adds GNOME Software with Flathub access. [Flathub](https://flathub.org/en/setup/Ubuntu)

</details>

## Files and clipboard

### Paste from your iPhone or iPad

1. Copy text or a link on your iPhone or iPad.
2. In the running VM, focus the field or console prompt where you want the text.
3. Tap the clipboard icon (**Paste**) in Lintra’s keyboard shortcut row.

Desktop keyboard paste supports single lines. Apps with GTK’s Unicode input shortcut can receive Unicode text. LineageOS keyboard paste supports basic Latin text. The console supports multiline paste when the guest application enables bracketed paste.

In desktop sessions, **Cut** and **Copy** work with the guest’s clipboard. Choose **⋯ → Paste Guest Clipboard** to paste text copied inside that guest. In console sessions, select output and tap **Copy** to put it on your iPhone or iPad clipboard.

### Open the sharing page and exchange files

1. Sign in to the guest’s graphical session. The guest needs a default web browser.
2. Open **⋯ → Files & Clipboard** and tap `http://10.0.2.4/` to launch the page in the guest’s browser. You can also use **Copy Address** and enter it manually in a browser inside the VM.
3. To send files to the guest, tap **Add from Files** in Lintra and download the files from the guest page. To send files back, choose them on the guest page and tap **Send Files**.

To view transfers on your device, open **Files**, choose **On My iPhone** or **On My iPad**, then open **Lintra → Shared Files**. All guests use the same folder. Give a new file a different name if a file with that name already exists.

### Exchange text through the sharing page

- **Guest to iPhone or iPad.** Paste text into **Paste guest text here** on the guest page and tap **Send to iOS**. In Lintra, open **Files & Clipboard → Copy Guest Text**.
- **iPhone or iPad to guest.** In Lintra’s **Files & Clipboard** panel, tap **Paste** next to **Send iOS Text**. On the guest page, tap **Get iOS Text**, then select and copy the result.

## Roadmap

These are proposed additions as Lintra grows.

| Priority | Feature | What it would add |
| --- | --- | --- |
| **Next** | Desktop setup recovery | Save installer logs, explain why setup stopped, and retry from the app. |
| **Next** | Disk checkpoints and backups | Take a checkpoint while a guest is shut down, restore after an upgrade, and export a VM for safekeeping. |
| **Later** | Multiple VMs per distro | Name and duplicate machines so a clean install and a test VM can live side by side. |
| **Later** | Per-VM performance settings | Pick RAM, CPU cores, and display resolution. Add a battery-saving preset for longer iPhone sessions. |
| **Later** | External displays and guest audio | Put the guest desktop on a monitor while the device provides input, and play guest sound through iOS. |
| **Later** | Local port forwarding | Open a web app running in the guest from Safari on the same device. |
| **Later** | More ARM64 guests | Evaluate Ubuntu 22.04 LTS, Ubuntu 26.10, and openSUSE Leap or Tumbleweed with boot and graphical login tests. |

## Build from source

Build on an Apple Silicon Mac with Xcode 27.1 or later.

```sh
brew install xcodegen qemu pkgconf meson ninja python
./scripts/build.sh
```

Pass your Apple development team and a bundle identifier it can provision to produce a signed IPA.

```sh
UBUNTUIOS_TEAM=YOUR_TEAM_ID UBUNTUIOS_BUNDLE_ID=your.bundle.id ./scripts/build.sh
```

| Build | Output | Developer connection |
| --- | --- | --- |
| Default | `build/ubuntuiOS.ipa` | Embedded VPN. The signing team needs the Network Extensions capability. |
| `UBUNTUIOS_VPN_MODE=external` | `build/ubuntuiOSExternalVPN.ipa` | Uses a separate installation of [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN). |

For a manual Xcode install, run `./scripts/prepare.sh` first. Create `ios/Signing.local.xcconfig` with the settings below to apply your signing team and bundle identifier to the app and its extensions. This file is ignored by Git.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
UBUNTUIOS_BUNDLE_ID = your.bundle.id
```

Open `ubuntuiOSLocal.xcodeproj` for the embedded VPN or `ubuntuiOS.xcodeproj` for the external VPN. Select the **ubuntuiOS** scheme and your device, then run. Keep **Debug executable** off in the Run scheme so Lintra can use its developer connection for JIT. The build script produces an unsigned Xcode build when you omit `UBUNTUIOS_TEAM`.

### Build unsigned release IPAs

```sh
./scripts/build.sh --unsigned
UBUNTUIOS_VPN_MODE=sidestore ./scripts/build.sh
```

- **`Lintra-v<version>-unsigned.ipa`** keeps the embedded VPN and JIT helper. Development-sign the app and its extensions with a team that supports the Network Extensions capability.
- **`Lintra-v<version>-SideStore.ipa`** is packaged for SideStore without embedded extensions. Set up StikDebug and your local VPN, then choose **Settings → Developer Connection → Enable JIT with StikDebug**. JIT support depends on your device and OS version. [SideStore JIT setup](https://docs.sidestore.io/docs/advanced/jit)

Both packages are written to `build/releases/`.

### Verify the engine and keyboard

```sh
make test-core test-terminal
```

To test a prepared ARM64 raw disk on the Mac, install `libslirp` through Homebrew and run `make build/winvm`. The test runner’s `--help` lists firmware, disk, and serial options.

[Experimental Vulkan renderer](docs/steam-frame/README.md#experimental-vulkan-renderer)

## Credits

| Project | Contribution |
| --- | --- |
| **WindowsiOS** by Ammaar Reshi and contributors | The ARM64 VM and virtual hardware Lintra adapts. The Windows iOS build also informed on-device pairing and desktop zoom. [Upstream WindowsiOS](https://github.com/ammaarreshi/WindowsiOS) · [Windows iOS](https://github.com/ibuhs/WindowsiOS) |
| **Henge / HengeVM** and **Husk** by Levii and contributors | ARM64 dynamic translation, the software MMU, iOS JIT integration, and dependency build work. [Henge](https://github.com/Leviidev/Henge) · [Henge PR #7](https://github.com/Leviidev/Henge/pull/7) · [Husk](https://github.com/Leviidev/Husk) |
| **Vehla for iOS and Vehla Cast** by Kaila Labs | Design reference for the keyboard, trackpad, and hinge-aware laptop layout. [Vehla](https://vehla.app/) |
| **StikDebug, StikJIT, and idevice** | StikDebug informed the developer connection workflow. The bundled helper uses StikJIT 2.0.1, and pairing uses Jackson Coxson’s idevice library. [StikDebug](https://github.com/StikDebug/StikDebug) · [StikJIT 2.0.1](https://github.com/StikDebug/StikJIT/releases/tag/2.0.1) · [idevice](https://github.com/jkcoxson/idevice) |
| **LocalDevVPN / StosVPN** by the SideStore Team, Stossy11, Magesh K, and contributors | The embedded packet tunnel and the external VPN option. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) · [Source fork](https://github.com/seomin0610/LocalDevVPN) · [StosVPN license](Tunnel/LocalDevVPN-LICENSE.txt) |
| **LinuxRunner, iSH, and ios-linuxkit** | Earlier Linux-on-iOS work credited by WindowsiOS. [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner) · [iSH](https://github.com/ish-app/ish) · [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit) |
| **TianoCore EDK2 and QEMU** | ArmVirt UEFI firmware and the QCOW2 disk format used by the image converter. [EDK2 ArmVirtPkg](https://github.com/tianocore/edk2/tree/master/ArmVirtPkg) · [QEMU QCOW2 specification](https://www.qemu.org/docs/master/interop/qcow2.html) |
| **VirtIO** | The device specification for Lintra’s virtual display, input, network, and storage interfaces. [OASIS VirtIO 1.2](https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html) |
| **libslirp, GLib, proxy-libintl, libffi, and PCRE2** | User-mode networking and its supporting libraries. [libslirp](https://gitlab.freedesktop.org/slirp/libslirp) · [UTM release mirror](https://github.com/utmapp/libslirp/releases/tag/v4.9.1-release-mirror) · [GLib](https://docs.gtk.org/glib/) · [proxy-libintl](https://github.com/frida/proxy-libintl) · [libffi](https://github.com/libffi/libffi) · [PCRE2](https://github.com/PCRE2Project/pcre2) |
| **zlib and XZ Utils** | Compressed QCOW2 clusters and the compressed FreeBSD and Kali disk downloads. [zlib](https://zlib.net/) · [XZ Utils](https://tukaani.org/xz/) |
| **LineageOS, android-lineage-qemu, and ZIPFoundation** | The ARM64 Android guest, its downloadable VM bundle, and the library used to unpack it. [LineageOS](https://github.com/LineageOS/android_device_virt_virtio_arm64) · [android-lineage-qemu](https://github.com/jqssun/android-lineage-qemu) · [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) |
| **cloud-init** | NoCloud first-boot account setup on supported guest images. [cloud-init NoCloud](https://docs.cloud-init.io/en/latest/reference/datasources/nocloud.html) |
| **GNOME, Xfce, LightDM, X.Org, and Wayland** | Desktop sessions, graphical sign-in, and the guest display stack. [GNOME](https://www.gnome.org/) · [Xfce](https://xfce.org/) · [LightDM](https://github.com/canonical/lightdm) · [X.Org](https://www.x.org/) · [Wayland](https://wayland.freedesktop.org/) |
| **GNOME Software, Flatpak, and Flathub** | App browsing and installation inside Ubuntu Desktop. [GNOME Software](https://apps.gnome.org/Software/) · [Flatpak](https://flatpak.org/) · [Flathub](https://flathub.org/) |

Thanks to the Ubuntu, Debian, Fedora, Alpine Linux, FreeBSD, Armbian, CentOS Stream, Arch Linux ARM, and Kali Linux communities for the guest images, packages, and artwork used in the catalog. [Guest sources](#arm64-guests) · [Artwork and third-party notices](THIRD_PARTY_NOTICES.md)

The build uses Xcode, Homebrew, XcodeGen, Meson, Ninja, pkgconf, and Python. [Xcode](https://developer.apple.com/xcode/) · [Homebrew](https://brew.sh/) · [XcodeGen](https://github.com/yonaskolb/XcodeGen) · [Meson](https://mesonbuild.com/) · [Ninja](https://ninja-build.org/) · [pkgconf](https://github.com/pkgconf/pkgconf) · [Python](https://www.python.org/)

The Lintra icon uses the project’s original artwork. [App artwork](app_icon.png)

## License

Lintra’s project code is licensed under the **GNU General Public License, version 2 or later** (`GPL-2.0-or-later`). Third-party projects retain their own terms. [Project license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
