#!/bin/bash
set -euo pipefail

KERNEL_TYPE_GUID="fe3a2a5d-4f32-41a7-b725-accc3285a309"
KERNEL_SECTORS=131072
ROOT_START=139264
MNT="/mnt/tarkin-emmc"
BACKUP_DIR="/var/lib/tarkin"
DEV=""
DRY_RUN=0
ERASE=0

die() { echo "[-] $*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Usage: sudo bash install-emmc.sh [--dry-run] [--erase-chromeos] [/dev/mmcblkN]

Copies the NixOS system you booted from a USB stick onto the internal eMMC of the
ASUS Chromebook CM1406. ChromeOS and everything stored on the eMMC are ERASED.

Run it from the NixOS USB stick. Make a ChromeOS recovery USB first: it is the only way back.

  --dry-run          show what would happen, write nothing
  --erase-chromeos   required to write; you must also type the device path
Environment: CONFIRM_ERASE=/dev/mmcblkN (non-interactive confirmation), FORCE_BOARD=1
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --erase-chromeos) ERASE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) [[ -z "$DEV" ]] || die "Unknown argument: $1"; DEV="$1"; shift ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Run as root: sudo bash install-emmc.sh"

missing=()
command -v cgpt >/dev/null 2>&1 || missing+=(nixpkgs#vboot_utils)
command -v sgdisk >/dev/null 2>&1 || missing+=(nixpkgs#gptfdisk)
command -v rsync >/dev/null 2>&1 || missing+=(nixpkgs#rsync)
if (( ${#missing[@]} > 0 )); then
  [[ -z "${TARKIN_EMMC_REEXEC:-}" ]] || die "Tools are still missing after nix shell: ${missing[*]}"
  command -v nix >/dev/null 2>&1 || die "Missing tools (${missing[*]}) and no nix to fetch them."
  echo "== Fetching tools with nix shell: ${missing[*]}"
  exec env TARKIN_EMMC_REEXEC=1 nix shell "${missing[@]}" -c bash "$0" "$@"
fi
for c in mkfs.ext4 e2fsck blockdev lsblk findmnt mount umount cmp dd udevadm nix-store awk df; do
  command -v "$c" >/dev/null 2>&1 || die "Required command is missing: $c"
done

if [[ "${FORCE_BOARD:-0}" != 1 ]]; then
  compat="$(tr '\0' ' ' 2>/dev/null < /proc/device-tree/compatible || true)"
  [[ "$compat" == *google,tarkin* ]] || die "This is not a google,tarkin board (compatible: ${compat:-unreadable}). FORCE_BOARD=1 overrides."
fi

part_path() {
  local disk="$1" n="$2"
  if [[ "$disk" == *[0-9] ]]; then echo "${disk}p${n}"; else echo "${disk}${n}"; fi
}

root_src="$(readlink -f "$(findmnt -no SOURCE /)")"
[[ -b "$root_src" ]] || die "Cannot find the device holding / (got: $root_src)."
pk="$(lsblk -no PKNAME "$root_src" | head -n 1)"
[[ -n "$pk" ]] || die "Cannot find the disk holding $root_src."
SRC_DISK="/dev/$pk"
SRC_P1="$(part_path "$SRC_DISK" 1)"
cgpt show -i 1 -t "$SRC_DISK" 2>/dev/null | grep -qi "$KERNEL_TYPE_GUID" || die "$SRC_DISK does not look like the Tarkin NixOS stick (partition 1 is not a ChromeOS kernel)."
(( $(blockdev --getsz "$SRC_P1") <= KERNEL_SECTORS )) || die "The kernel partition of $SRC_DISK is larger than expected."

if [[ -z "$DEV" ]]; then
  cands=()
  for b in /sys/block/mmcblk[0-9]*; do
    [[ -e "$b" ]] || continue
    n="$(basename "$b")"
    [[ "$n" =~ ^mmcblk[0-9]+$ ]] || continue
    [[ "$(cat "$b/removable" 2>/dev/null)" == 0 ]] || continue
    cands+=("/dev/$n")
  done
  (( ${#cands[@]} == 1 )) || die "Cannot pick the internal eMMC automatically (found: ${cands[*]:-none}). Pass it as the last argument."
  DEV="${cands[0]}"
fi
[[ -b "$DEV" ]] || die "$DEV is not a block device."
[[ "$(readlink -f "$DEV")" != "$(readlink -f "$SRC_DISK")" ]] || die "$DEV is the drive NixOS is running from."
[[ -z "$(lsblk -nlo MOUNTPOINTS "$DEV" | tr -d '[:space:]')" ]] || die "$DEV has mounted partitions. Unmount them first."

part1="$(part_path "$DEV" 1)"
part2="$(part_path "$DEV" 2)"
total_sectors="$(blockdev --getsz "$DEV")"
used_bytes="$(df -B1 --output=used / | tail -n 1 | tr -d ' ')"
root_bytes=$(( (total_sectors - ROOT_START - 2048) * 512 ))
need_bytes=$(( used_bytes + 4 * 1024 * 1024 * 1024 ))
(( total_sectors > ROOT_START + 16 * 2097152 )) || die "$DEV is smaller than 16 GiB."
(( root_bytes >= need_bytes )) || die "The system uses $((used_bytes / 1048576)) MiB and needs room to grow; $DEV is too small."

echo "=== Install NixOS on the internal eMMC (CM1406) ==="
echo "Source:  $SRC_DISK (running system, $((used_bytes / 1048576)) MiB used)"
echo "Target:  $DEV"
lsblk -o NAME,SIZE,MODEL,TYPE,FSTYPE,LABEL "$DEV"
echo
echo "Current partition table of $DEV:"
cgpt show "$DEV" || true
echo
echo "Plan:"
echo "  1. save the partition table of $DEV to $BACKUP_DIR"
echo "  2. erase $DEV (ChromeOS, its settings and local files) and create: p1 kernel (64 MiB), p2 ext4 NIXOS (rest)"
echo "  3. copy the signed kernel from $SRC_P1 to $part1"
echo "  4. copy the running system to $part2"
echo "  5. mark $part1 as the bootable kernel"
echo
echo "Afterwards: unplug the USB stick and boot the Chromebook (Ctrl+D at the OS verification screen)."
echo "Two drives with the label NIXOS at once can confuse the system: boot the eMMC without the stick."

if (( DRY_RUN )); then
  echo "=== DRY RUN: nothing was written ==="
  exit 0
fi

(( ERASE )) || die "Refusing to erase $DEV without --erase-chromeos."
echo
echo "ChromeOS will be erased. Without a ChromeOS recovery USB you cannot go back."
if [[ "${CONFIRM_ERASE:-}" != "$DEV" ]]; then
  [[ -t 0 ]] || die "No terminal to confirm. Set CONFIRM_ERASE=$DEV to confirm non-interactively."
  read -r -p "Type the device path ($DEV) to erase it: " typed
  [[ "$typed" == "$DEV" ]] || die "Not confirmed."
fi

cleanup() {
  local rc=$?
  mountpoint -q "$MNT" 2>/dev/null && umount "$MNT" 2>/dev/null || true
  rmdir "$MNT" 2>/dev/null || true
  if (( rc != 0 )); then echo "[-] Stopped (exit $rc). If $DEV is half written, run this script again, or restore ChromeOS with a recovery USB." >&2; fi
}
trap cleanup EXIT

settle() { udevadm settle --timeout=15 2>/dev/null || sleep 2; }

mkdir -p "$BACKUP_DIR"
stamp="$(date +%Y%m%d-%H%M%S)"
sgdisk --backup="$BACKUP_DIR/emmc-gpt-backup-$stamp.bin" "$DEV" >/dev/null
cgpt show "$DEV" > "$BACKUP_DIR/emmc-gpt-backup-$stamp.txt"
echo "== Partition table saved to $BACKUP_DIR/emmc-gpt-backup-$stamp.* (copy it somewhere safe)"

echo "== Partitioning $DEV"
dd if=/dev/zero of="$DEV" bs=512 seek="$ROOT_START" count=8192 conv=notrunc,fsync status=none
cgpt create "$DEV"
cgpt boot -p "$DEV"
cgpt add -i 1 -t kernel -b 8192 -s "$KERNEL_SECTORS" -l KERN-A -S 1 -T 1 -P 15 "$DEV"
expected2=$((total_sectors - ROOT_START - 2048))
cgpt add -i 2 -t data -b "$ROOT_START" -s "$expected2" -l ALARM "$DEV"
size2=0
for _ in 1 2 3 4 5; do
  sync; blockdev --flushbufs "$DEV" 2>/dev/null || true
  { command -v partx >/dev/null 2>&1 && partx -u "$DEV" 2>/dev/null; } || { command -v partprobe >/dev/null 2>&1 && partprobe "$DEV" 2>/dev/null; } || blockdev --rereadpt "$DEV" 2>/dev/null || true
  settle
  size2="$(blockdev --getsz "$part2" 2>/dev/null || echo 0)"
  (( size2 >= expected2 - 4096 )) && break
  sleep 2
done
cgpt show "$DEV"
[[ -b "$part1" && -b "$part2" ]] || die "The partition device nodes did not appear for $DEV. Reboot the stick and run again."
(( size2 >= expected2 - 4096 )) || die "The kernel still sees the old partition table of $DEV. Reboot the stick and run again."

echo "== Copying the signed kernel to $part1"
dd if="$SRC_P1" of="$part1" bs=1M conv=fsync status=none
cmp -n $((KERNEL_SECTORS * 512)) "$SRC_P1" "$part1" || die "The kernel copy on $part1 does not match."

echo "== Formatting $part2 as ext4 (label NIXOS)"
mkfs.ext4 -F -L NIXOS "$part2"
mkdir -p "$MNT"
mount "$part2" "$MNT"

echo "== Copying the system (several minutes)"
mkdir -p "$MNT"/{proc,sys,dev,run,tmp,mnt,var/tmp}
chmod 1777 "$MNT/tmp" "$MNT/var/tmp"
rsync -aHAX -x --numeric-ids --info=progress2 \
  --exclude=/proc/ --exclude=/sys/ --exclude=/dev/ --exclude=/run/ --exclude=/tmp/ --exclude=/mnt/ \
  --exclude=/var/tmp/ --exclude=/var/log/journal/ --exclude=/lost+found/ --exclude=/nix/var/nix/db/ \
  / "$MNT/"
mkdir -p "$MNT/nix/var/nix/db"
nix-store --dump-db > "$MNT/nix-path-registration"
[[ -L "$MNT/sbin/init" ]] || die "/sbin/init is missing on the copy."
[[ -e "$MNT/nix/var/nix/profiles/system/init" ]] || die "The system profile is missing on the copy."
sync
umount "$MNT"

echo "== Checking the new file system"
e2fsck -fn "$part2" || die "The file system check on $part2 failed."

cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
cgpt show "$DEV"
sync

cat <<'DONE'

=== Done ===
1. Power off, unplug the USB stick.
2. Power on. At the OS verification screen press Ctrl+D (or wait).
3. If it does not boot, plug the stick and boot it with Ctrl+U, then run this script again.
To go back to ChromeOS, use a ChromeOS recovery USB.
DONE
