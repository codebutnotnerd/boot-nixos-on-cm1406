# NixOS on the ASUS Chromebook CM1406

NixOS for the ASUS Chromebook CM1406 (`google,tarkin`, MediaTek MT8189), booted from a USB stick. Port of the Arch Linux ARM stick project.

Experimental. It has only been tried on one machine, it erases the target USB drive, and you use it at your own risk.

## How it boots

The Chromebook stays in Developer Mode and boots the ChromeOS kernel, re-signed with the developer keys and stored in partition 1 of the stick. Partition 2 holds the NixOS root. NixOS does not bring its own kernel, initrd or boot loader: `/sbin/init` points to the system profile, so `nixos-rebuild switch` works without touching the kernel. ChromeOS modules and firmware are copied to the stick.

## Desktops

Set with `tarkin.desktop` in `nixos/configuration.nix`:

- `none`: on-screen terminal (cage + foot)
- `niri`, `hyprland`: Wayland compositors, on the Mali-G57 GPU when libmali is ready
- `kwin`: KWin with a foot terminal
- `plasma`: KDE Plasma 6

KWin and Plasma try the Mali GPU first and fall back to software rendering. Only the compositor runs on the GPU; applications still render on the CPU. Plasma on libmali is not fully validated.

## Install

You need a Chromebook CM1406 in Developer Mode, a USB stick you can erase, and a network connection in ChromeOS.

1. Copy `install.sh` to ChromeOS Downloads.
2. Open VT2 (`Ctrl`+`Alt`+`Refresh`, user `chronos`) with the stick plugged in.
3. Run:

```
sudo bash /home/chronos/user/MyFiles/Downloads/install.sh --dry-run
sudo bash /home/chronos/user/MyFiles/Downloads/install.sh
```

If the root filesystem is not found locally, the script downloads the prebuilt Plasma / `fr` build from the v2026.12.12 release (two pieces plus checksum, about 3.4 GB) into `/var/tmp`, joins them, checks the checksum and writes the stick. You need about 7 GB free in `/var/tmp`. You can also put a `.tar.gz`, a `.zip` or the `.part-*` pieces with their `.sha256` in ChromeOS Downloads, or use `--rootfs`.

Options: `--rootfs FILE`, `--rootfs-url URL`, `--wifi-ssid NAME`, `--mali-source FILE`, `--no-gpu`, `--dry-run`, and a target device as the last argument. `ALLOW_NO_WIFI=1`, `WIFI_COUNTRY=FR` and `FORCE_BOARD=1` are read from the environment.

Boot from the stick with `Ctrl`+`U`. If it does not come up, run the installer again; it keeps a log in `/var/tmp/tarkin-nixos-install.log`.

libmali is ARM's proprietary driver. It is copied from ChromeOS during the install and prepared at boot by `tarkin-mali-setup`. With `--no-gpu` the desktop runs on the CPU.

## if you want to build the root filesystem yourself (optionnal)

On an aarch64 Linux with Nix and flakes (the Crostini terminal of the Chromebook works):

```
bash scripts/build-nixos-rootfs.sh --desktop plasma --keymap fr
```

Then pass the result to `install.sh --rootfs`. Without options, the build uses `nixos/configuration.nix`. Release builds are made by `.github/workflows/build-rootfs.yml` on `v*` tags and split into pieces under 2 GiB (`scripts/split-for-release.sh`); join them with `cat X.tar.gz.part-* > X.tar.gz`.

After boot, change settings in `/etc/nixos-cm1406/nixos/configuration.nix` and apply them with:

```
sudo nixos-rebuild switch --flake /etc/nixos-cm1406#cm1406
```

## Install to the internal eMMC (experimental)

Erases ChromeOS and everything on the internal eMMC. Make a ChromeOS recovery USB first; it is the only way back. Run it from the NixOS USB stick you booted:

```
sudo bash /etc/nixos-cm1406/install-emmc.sh --dry-run
sudo bash /etc/nixos-cm1406/install-emmc.sh --erase-chromeos
```

It copies the running system and its signed kernel to the eMMC and asks you to type the device path. Boot the eMMC with the stick unplugged, because both carry the label `NIXOS`.

## Commands on the installed system

- `sudo tarkin-doctor`: quick checks and a report file in your home folder.
- `tarkin-version`: installed version and commit.
- `sudo tarkin-sync [--switch]`: fetch the latest system files from GitHub and test them.
- `sudo tarkin-update`: update nixpkgs (flake.lock).

## Layout

| Path | Contents |
|---|---|
| `install.sh` | single-file USB installer |
| `flake.nix` | nixos-26.11, aarch64, configuration `cm1406` |
| `nixos/cm1406.nix` | boot setup, sysctl, logind, touchpad quirk |
| `nixos/tarkin.nix` | user, console, Wi-Fi, sound, touchpad, desktop selection |
| `nixos/plasma.nix` | KWin and Plasma sessions |
| `nixos/mali.nix`, `nixos/mali-pkgs.nix` | Mali-G57 stack: EGL shim, probes, libmali setup |
| `nixos/src/` | shim and probe sources, RELR patcher, script templates |
| `scripts/` | rootfs build, release splitting, kernel command line tool |

## Limitations

- Suspend is disabled.
- No firewall (netfilter support of the ChromeOS kernel is untested).
- Only the CM1406 has been tested.
- Internal storage (eMMC) install is experimental: `install-emmc.sh` erases ChromeOS (see above).

MIT license, see `LICENSE`.
