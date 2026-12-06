# Prepare Steam Frame OS for Lintra

Lintra 1.5 can import an ARM64 SteamOS disk and boot it locally on iPhone or iPad. The prepared disk uses SteamOS from Valve’s Steam Frame recovery image with an ARM64 kernel and UEFI boot image suited to Lintra’s virtual hardware. The public build supports the serial console and a software-rendered KDE Plasma X11 session.

Get the recovery image directly from Valve and review its terms before using it. Keep the archive and the prepared VM disk on your own devices. The Lintra releases contain the app only. [Valve’s Steam Frame download](https://store.steampowered.com/steamos/download/?ver=steamframe-qdl)

## SteamOS on iPhone Duo

<table>
  <tr>
    <td align="center" valign="top">
      <a href="../images/steamos-duo-laptop.webp"><img src="../images/steamos-duo-laptop.webp" alt="SteamOS KDE Plasma on a half-folded iPhone Duo with Lintra’s keyboard and trackpad below the hinge" width="220"></a>
      <br><strong>KDE Plasma in laptop mode</strong>
    </td>
    <td align="center" valign="top">
      <a href="../images/steamos-duo-controller.webp"><img src="../images/steamos-duo-controller.webp" alt="Steam Big Picture on an unfolded iPhone Duo mounted in a game controller" width="370"></a>
      <br><strong>Big Picture with a controller</strong>
      <br><br>
      <a href="../images/steamos-big-picture.webp"><img src="../images/steamos-big-picture.webp" alt="Steam Big Picture showing the recent games row and Lintra’s RAM and thermal overlay" width="370"></a>
      <br><strong>Steam Big Picture</strong>
    </td>
  </tr>
</table>

## What you need

- An iPhone, iPhone Duo, or iPad on iOS or iPadOS 26 or later with Lintra 1.5 signed and JIT enabled. [Lintra setup](../../README.md#getting-started) · [Signing options](../../README.md#build-unsigned-release-ipas)
- A Mac with Homebrew, or a Linux machine with Python 3 and `qemu-img`, to unpack and convert the image.
- An ARM64 Arch Linux ARM environment for building the boot image. It can be a Linux VM on an Apple Silicon Mac. The kernel and modules used in the original boot test were from `linux-aarch64` version `7.1.6-1`, which reports `7.1.6-1-aarch64-ARCH`. Use the matching kernel and modules from the same Arch Linux ARM package. Other kernel and recovery versions need their own boot test. [Arch Linux ARM generic AArch64 setup](https://archlinuxarm.org/platforms/armv8/generic)
- Free storage for the archive, its 32 GiB raw disk, and conversion scratch space. Budget **at least 45 GiB free** on the computer if extracting there. The tested QCOW2 was about 3.9 GiB. On the mobile device, leave room for both the transferred QCOW2 and the installed VM, plus any applications you add inside SteamOS.

## 1. Extract Valve’s system disk

Download the **Steam Frame QDL image** from Valve. This guide follows the layout of `steamframe-oobe-repair-qdl-20260922.5153644-0.3.0.tar.gz`. Run the following from the Lintra checkout and update the archive path to match your download.

```sh
brew install qemu python
mkdir -p work/steam-frame
archive="$HOME/Downloads/steamframe-oobe-repair-qdl-20260922.5153644-0.3.0.tar.gz"
tar -xzf "$archive" -C work/steam-frame ./lun0.img
```

On Linux, install QEMU’s disk tools and Python through your distribution and use the same extraction command. If Valve changes the archive layout, use `tar -tzf "$archive"` to find the exact member name.

`lun0.img` contains the SteamOS system partitions. The archive’s flash tools and other LUNs are for the headset. All steps here operate on files.

## 2. Build the ARM64 boot image

Run this section **inside the ARM64 Arch Linux ARM environment** with the Lintra repository available there. Install `mkinitcpio`, the ARM64 systemd EFI stub, `binutils`, `dosfstools`, and `mtools` through its package manager. Use the kernel and module directory from the same `linux-aarch64` package. Arch Linux ARM usually places the EFI-capable kernel at `/boot/Image`. If your package mirror has moved on from 7.1.6, use your saved package, build the matching recipe from Arch Linux ARM’s package history, or smoke-test a newer kernel with its own modules. [Arch Linux ARM kernel recipes](https://github.com/archlinuxarm/PKGBUILDs/tree/master/core/linux-aarch64)

The included initramfs hook mounts Steam Frame’s persistent `var-A` and `home` partitions and gives the VM its own writable `/etc` overlay. The kernel command line brings up the PL011 serial console and starts the guest in multi-user mode. [Initramfs configuration](../../scripts/steam-frame/mkinitcpio.conf) · [mkinitcpio manual](https://man.archlinux.org/man/mkinitcpio.8)

From the Lintra checkout inside the ARM64 builder, run:

```sh
set -eu
boot_dir="$PWD/work/steam-frame"
kernel_release=$(uname -r)
kernel_image=/boot/Image
mkdir -p "$boot_dir"
test -r "$kernel_image"
test -d "/usr/lib/modules/$kernel_release"

printf '%s\n' 'root=PARTLABEL=rootfs-A rootfstype=btrfs rootwait ro console=ttyAMA0,115200n8 systemd.unit=multi-user.target systemd.gpt_auto=no' > "$boot_dir/cmdline"

hook_dir="$boot_dir/hooks"
mkdir -p "$hook_dir"
cp -R /usr/lib/initcpio/install /usr/lib/initcpio/hooks "$hook_dir/"
cp scripts/steam-frame/install/lintra_steamframe "$hook_dir/install/"
cp scripts/steam-frame/hooks/lintra_steamframe "$hook_dir/hooks/"

sudo mkinitcpio \
  --hookdir "$hook_dir" \
  --config "$PWD/scripts/steam-frame/mkinitcpio.conf" \
  --kernel "$kernel_release" \
  --kernelimage "$kernel_image" \
  --cmdline "$boot_dir/cmdline" \
  --uki "$boot_dir/BOOTAA64.EFI" --nopost

truncate -s 128M "$boot_dir/esp.fat"
mkfs.fat -S 512 -n LINTRA_EFI "$boot_dir/esp.fat"
mmd -i "$boot_dir/esp.fat" ::/EFI ::/EFI/BOOT
mcopy -i "$boot_dir/esp.fat" "$boot_dir/BOOTAA64.EFI" ::/EFI/BOOT/BOOTAA64.EFI
mdir -i "$boot_dir/esp.fat" ::/EFI/BOOT
```

The directory listing should show `BOOTAA64.EFI`. Copy **`esp.fat`** back to the computer holding `lun0.img`, alongside it in `work/steam-frame/`. If the builder’s kernel or modules are missing, resolve that before proceeding. In particular, the initramfs needs VirtIO Ethernet for package downloads and Lintra’s file sharing, and VirtIO GPU for the Plasma display.

## 3. Convert the disk and check it

Back on the computer with both files, run this from the Lintra checkout:

```sh
python3 scripts/prepare_steam_frame_disk.py \
  work/steam-frame/lun0.img \
  work/steam-frame/esp.fat \
  work/steam-frame/Steam-Frame-Lintra.qcow2

qemu-img info work/steam-frame/Steam-Frame-Lintra.qcow2
```

The converter translates the GPT from 4 KiB sectors to Lintra’s 512-byte sectors while keeping the partition contents and identifiers in place. It replaces the EFI partition and writes a standalone compressed QCOW2. The expected virtual capacity for the tested archive is **32 GiB**. The source LUN remains available for another build.

For a console smoke test on Apple Silicon, set up the [Lintra Mac runner](../../README.md#verify-the-engine-and-keyboard) and run `./scripts/prepare.sh` if you have not yet generated the firmware. Boot a disposable raw copy with fresh firmware variables:

```sh
qemu-img convert -f qcow2 -O raw -S 4k \
  work/steam-frame/Steam-Frame-Lintra.qcow2 work/steam-frame/test.raw
cp Resources/Firmware/vars-template.fd work/steam-frame/test-vars.fd
build/winvm --code Resources/Firmware/code.fd \
  --vars work/steam-frame/test-vars.fd --disk work/steam-frame/test.raw \
  --headless --serial --cpus 2 --ram 2048
```

Wait for `frame login:`. Sign in as `steamos`. On the tested factory image, press Return if prompted for the initial password. Run `sudo systemctl poweroff` when finished.

## 4. Transfer and import on iPhone or iPad

1. Transfer **`Steam-Frame-Lintra.qcow2`** using AirDrop, iCloud Drive, or external storage. If using iCloud Drive, download the file in Files before importing it.
2. Open Lintra, enable JIT, and tap **SteamOS → Import Disk**. Choose the QCOW2 in Files and wait for the card to show **Installed**.
3. Tap **Start** and wait for `frame login:`. Sign in as `steamos` with the guest’s password. Set a local guest password with `passwd` if the recovery image uses a blank password.
4. Confirm the expected mounts and a network route.

   ```sh
   uname -r
   findmnt /var
   findmnt /home
   ip route
   ```

A normal Lintra guest receives a default route via `10.0.2.2`. If Ethernet is missing, check that the initramfs includes `virtio_net`. The [network setup script](../../Resources/SetupSteamFrameNetwork.sh) is a recovery option when you can supply the three matching kernel modules offline.

## 5. Expand storage and start Plasma

The factory image’s `/home` partition is only 100 MiB. The Steam client setup requires at least 3 GiB free in `/home` for unpacking. Leave additional space for updates, apps, and games.

1. Shut down the guest with `sudo systemctl poweroff`.
2. Open the Lintra gear menu, then **SteamOS VM Disk**. Choose a larger capacity, such as **64 GiB**, and tap **Expand Disk**.
3. Start the guest again and sign into the console. Lintra uses its setup disk to expand `/home`. Check the result with `df -h /home`. The app uses real device storage as data is written into the virtual disk, so check free space in iOS or iPadOS before large installs.

For the first Plasma setup, put [SetupSteamFramePlasma.sh](../../Resources/SetupSteamFramePlasma.sh) in Lintra Shared Files. Use **⋯ → Files & Clipboard → Add from Files**, or copy the script to **Files → On My iPhone/iPad → Lintra → Shared Files**. With SteamOS running, fetch the script in its console and run it:

```sh
curl -fsS http://10.0.2.4/SetupSteamFramePlasma.sh -o /tmp/SetupSteamFramePlasma.sh
sudo sh /tmp/SetupSteamFramePlasma.sh
sudo systemctl poweroff
```

Tap **SteamOS → Plasma** after shutdown. If Plasma is still waiting, open the console and inspect `journalctl -b -u lintra-steam-frame-plasma -u sddm`. When the desktop is ready, use **⋯ → Open Desktop**. On the Duo in laptop mode, the keyboard and trackpad sit below the display.

## 6. Try the Steam client

The tested Valve archive contains an ARM64 Steam client in `/usr/lib/steam/steam.tar.zst`. Put [SetupSteamFrameClient.sh](../../Resources/SetupSteamFrameClient.sh) and [LaunchSteamFrameClient.sh](../../Resources/LaunchSteamFrameClient.sh) in Lintra Shared Files. In the guest console, as `steamos`, run:

```sh
curl -fsS http://10.0.2.4/SetupSteamFrameClient.sh -o /tmp/SetupSteamFrameClient.sh
sh /tmp/SetupSteamFrameClient.sh
mkdir -p "$HOME/.local/bin"
curl -fsS http://10.0.2.4/LaunchSteamFrameClient.sh -o "$HOME/.local/bin/lintra-steam"
chmod +x "$HOME/.local/bin/lintra-steam"
```

Open **Konsole inside Plasma** and run `~/.local/bin/lintra-steam` so Steam inherits the graphical session. Give the first update and verification time to finish. If it closes, wait before launching it again.

### If Steam reports a GLX error

The Duo demonstration used Mesa’s CPU renderer, llvmpipe. The launcher looks for its libraries in `/var/lib/lintra/lintra-gl/lib` and its drivers in `lib/dri`. The tested stack used Debian 13 ARM64 packages. Prepare it on a Debian 13 ARM64 machine or VM, using a new working directory:

```sh
mkdir -p mesa-packages mesa-extracted lintra-gl/lib
(
  cd mesa-packages
  apt download libglx-mesa0 libgl1-mesa-dri mesa-libgallium libgbm1 \
    libllvm19 libedit2 libxml2 libz3-4 libsensors5
)
for package in mesa-packages/*.deb; do
  dpkg-deb -x "$package" mesa-extracted
done
cp -a mesa-extracted/usr/lib/aarch64-linux-gnu/. lintra-gl/lib/
tar -czf lintra-software-gl.tar.gz lintra-gl
```

Put `lintra-software-gl.tar.gz` in Lintra Shared Files. In the SteamOS console, install it into a dedicated directory and configure the Xorg session to use the same libraries:

```sh
curl -fsS http://10.0.2.4/lintra-software-gl.tar.gz -o /tmp/lintra-software-gl.tar.gz
sudo install -d /var/lib/lintra /etc/systemd/system/sddm.service.d
sudo tar -xzf /tmp/lintra-software-gl.tar.gz -C /var/lib/lintra
printf '%s\n' '[Service]' \
  'Environment=LIBGL_DRIVERS_PATH=/var/lib/lintra/lintra-gl/lib/dri LD_LIBRARY_PATH=/var/lib/lintra/lintra-gl/lib LP_NUM_THREADS=1' |
  sudo tee /etc/systemd/system/sddm.service.d/92-lintra-glx.conf >/dev/null
sudo systemctl daemon-reload
sudo systemctl restart sddm
```

This signs out of Plasma and restarts the graphical session. After Plasma returns, open Konsole and try the Lintra launcher again. First-run Steam setup can vary with Valve’s image and client updates. [Debian Mesa package](https://packages.debian.org/trixie/arm64/libglx-mesa0)

**Performance Mode** is in Lintra Settings after SteamOS is imported. It requests two virtual CPUs and an 800 × 600 desktop at the next Plasma boot. **Show RAM and Thermal Status** displays Lintra’s memory footprint and the device’s thermal state. The Steam login, library, and Big Picture worked on the development Duo. On-screen GPU acceleration, Gaming Mode, and reliable game launches remain experimental.

## Experimental Vulkan renderer

The optional Venus renderer is a separate development build. From an Apple Silicon Mac, run `./scripts/build_venus_deps.sh macos` and `make winvm-venus`, then start `build/winvm-venus` with `LINTRA_VENUS=1` and the usual VM arguments, including `--desktop-media`. Configure the guest with Mesa’s Venus driver.

For an unsigned iOS renderer test app, run `./scripts/prepare.sh`, `./scripts/build_venus_deps.sh ios`, then `make ios-app-venus`. The output is under `build/ios-venus/Xcode`. The development test uses `LINTRA_VENUS=1` in its launch environment. On the Duo, a development build passed Vulkan image readback, semaphore file-descriptor transfer, and offscreen Gamescope compositing. On-screen performance and game compatibility are still under test. [Third-party notices](../../THIRD_PARTY_NOTICES.md#experimental-vulkan-renderer)

[Back to the Lintra README](../../README.md)
