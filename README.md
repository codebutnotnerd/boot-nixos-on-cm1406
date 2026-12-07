# NixOS on the ASUS Chromebook CM1406

This project runs NixOS on the ASUS Chromebook CM1406 (`google,tarkin`, MediaTek MT8189). It uses the Chromebook kernel and Developer Mode signing keys. The USB installer erases the selected USB drive; it does not install to the internal eMMC.

## Desktop

Choose the session in `nixos/configuration.nix` with `tarkin.desktop`:

- `none`: terminal only
- `niri` or `hyprland`: Wayland compositor
- `kwin`: KWin with a foot terminal
- `plasma`: KDE Plasma 6

The Niri and Hyprland sessions use the Mali GPU when the libmali setup is ready. KWin and Plasma try the Mali path and fall back to software rendering if it cannot start. GPU support is aimed at the compositor; it does not enable hardware acceleration in every application.

## Prebuilt root filesystems (GitHub Releases)

Each release publishes the root filesystem for several variants (`plasma`, `niri`, `none` x `fr`, `us`), so you do not have to build anything. Download all the `.part-*` files of one variant and its `.sha256`, put them in the same folder, then rebuild the archive:

```sh
cat nixos-cm1406-plasma-fr-rootfs.tar.gz.part-* > nixos-cm1406-plasma-fr-rootfs.tar.gz
sudo bash install/install-nixos.sh --rootfs nixos-cm1406-plasma-fr-rootfs.tar.gz /dev/sdX
```

The installed system keeps its variant: `nixos-rebuild switch --flake /etc/nixos-cm1406#cm1406` uses the same desktop and keymap. Releases are built by `.github/workflows/build-rootfs.yml` when a `v*` tag is pushed. To build one variant yourself: `bash scripts/build-nixos-rootfs.sh --desktop plasma --keymap fr`.

## Build

Build the root filesystem on the device or in an AArch64 Crostini container with Nix and flakes enabled:

```sh
bash scripts/build-nixos-rootfs.sh
```

This creates `nixos-cm1406-rootfs.tar.gz` and its `.sha256` file. Copy both files and the project directory to ChromeOS Downloads.

## Install to a USB drive

Boot ChromeOS in Developer Mode and open VT2. From the project directory, identify the USB device and run the dry run first:

```sh
sudo bash install/install-nixos.sh --dry-run /dev/sdX
```

Replace `/dev/sdX` with the whole USB drive, not a partition. Check the displayed target before installing:

```sh
sudo bash install/install-nixos.sh /dev/sdX
```

The installer erases that USB drive. It leaves the internal eMMC alone. It checks the root filesystem archive against its checksum before writing. It copies libmali from ChromeOS when available; use `--mali-source FILE` to provide a library manually, or `--no-gpu` to skip it.

VT2 uses a QWERTY layout. When setting the password, use only characters that can be typed correctly there: `b c d e f g h i j k l n o p r s t u v x`.

Boot from the USB drive with `Ctrl`+`U`. If it does not boot, run `sudo bash scripts/set-cmdline.sh /dev/sdX --debug` from ChromeOS, boot once more, then inspect `/sys/fs/pstore/console-ramoops-0`.

## After boot

The installed configuration is in `/etc/nixos-cm1406`.

```sh
sudo nixos-rebuild switch --flake /etc/nixos-cm1406#cm1406
sudo tarkin-gpu-check
```

The GPU setup state is stored in `/var/lib/tarkin/gpu/`. The KDE session log is `~/tarkin-kde.log`. To force software rendering, set `TARKIN_RENDER=software` in `/etc/tarkin/console.env`.

## Limitations

- The ChromeOS kernel rejects the configured `vm.mmap_rnd_bits` value, so the incompatible sysctl setting is omitted.
- The kernel has no virtual consoles. `Ctrl`+`Alt`+`F2` is not available in NixOS.
- Use `nixos-rebuild test` before `switch` when changing the desktop.
- Smooth mode, Vitrum Plus and the Widevine helper are not ported.
- The project has been tested on a CM1406 for boot, Wi-Fi, Mali probes, Niri startup and Plasma startup. `gpuapp`, installation on other units and the behaviour of every Plasma component have not been fully tested.

MIT license. See `LICENSE`.
