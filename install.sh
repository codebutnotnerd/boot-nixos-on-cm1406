#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd /var/tmp || { echo "[-] Cannot enter /var/tmp." >&2; exit 1; }
KERNEL_TYPE_GUID="fe3a2a5d-4f32-41a7-b725-accc3285a309"

tarkin_usb_boot_flags() {
  local n
  for n in dev_boot_external dev_boot_usb; do
    if crossystem "$n" >/dev/null 2>&1; then
      printf '%s\n' "$n"
    fi
  done
  return 0
}

tarkin_usb_boot_state() {
  local n
  n="$(tarkin_usb_boot_flags | head -n 1)"
  [[ -n "$n" ]] || return 1
  printf '%s=%s\n' "$n" "$(crossystem "$n" 2>/dev/null)"
}

tarkin_enable_usb_boot() {
  local flags=() n v
  mapfile -t flags < <(tarkin_usb_boot_flags)
  if (( ${#flags[@]} == 0 )); then
    echo "crossystem knows neither dev_boot_external nor dev_boot_usb." >&2
    return 1
  fi
  for n in "${flags[@]}"; do
    crossystem "$n=1" >/dev/null 2>&1 || true
  done
  crossystem dev_boot_signed_only=0 >/dev/null 2>&1 || true
  v="$(crossystem "${flags[0]}" 2>/dev/null || true)"
  if [[ "$v" != 1 ]]; then
    echo "${flags[0]} reads back as '$v' after setting it to 1." >&2
    return 1
  fi
  v="$(crossystem dev_boot_signed_only 2>/dev/null || true)"
  if [[ "$v" != 0 ]]; then
    echo "dev_boot_signed_only reads back as '$v' after setting it to 0." >&2
    return 1
  fi
  return 0
}

tarkin_part() {
  if [[ "$1" =~ [0-9]$ ]]; then printf '%sp%s\n' "$1" "$2"; else printf '%s%s\n' "$1" "$2"; fi
}

tarkin_is_safe_usb_disk() {
  local dev="$1" name
  name="$(basename "$dev")"
  case "$dev" in *mmcblk*) echo "$dev looks like the internal eMMC." >&2; return 1 ;; esac
  [[ -b "$dev" && -d "/sys/block/$name" ]] || { echo "$dev is not a whole disk." >&2; return 1; }
  [[ "$(readlink -f "/sys/class/block/$name")" == *"/usb"* ]] || { echo "$dev is not a USB disk." >&2; return 1; }
  if [[ "$(rootdev -s -d 2>/dev/null || true)" == "$dev" ]]; then
    echo "$dev is the disk ChromeOS runs from." >&2
    return 1
  fi
  if tarkin_disk_hosts_system "$dev"; then
    echo "$dev holds a ChromeOS system folder (/, /usr/local, /home, /var or the stateful partition)." >&2
    return 1
  fi
  return 0
}

TARKIN_SYS="${TARKIN_SYS:-/sys}"
TARKIN_PROC="${TARKIN_PROC:-/proc}"

tarkin_disk_nodes() {
  local name dir p
  name="$(basename "$1")"
  dir="$TARKIN_SYS/block/$name"
  [[ -r "$dir/dev" ]] || return 1
  printf '%s %s\n' "$name" "$(cat "$dir/dev")"
  for p in "$dir/$name"*; do
    [[ -r "$p/dev" ]] || continue
    printf '%s %s\n' "$(basename "$p")" "$(cat "$p/dev")"
  done
  return 0
}

tarkin_devnum() {
  local ma="${1%%:*}" mi="${1#*:}"
  echo $(( ((ma & 0xfff) << 8) | (mi & 0xff) | ((mi & ~0xff) << 12) | ((ma & ~0xfff) << 32) ))
}

tarkin_disk_hosts_system() {
  local nodes ids
  nodes="$(tarkin_disk_nodes "$1")" || return 1
  ids="$(awk '{ print $2 }' <<<"$nodes" | tr '\n' ' ')"
  [[ -r "$TARKIN_PROC/1/mountinfo" ]] || return 1
  awk -v ids=" $ids" '
    index(ids, " " $3 " ") && ($5 == "/" || $5 == "/usr/local" || $5 == "/home" || $5 == "/var" || $5 == "/mnt/stateful_partition") { found = 1 }
    END { exit !found }
  ' "$TARKIN_PROC/1/mountinfo"
}

tarkin_proc_name() {
  local c
  c="$(cat "$TARKIN_PROC/$1/comm" 2>/dev/null || true)"
  printf '%s' "${c:-?}"
}

tarkin_stick_blockers() {
  local dev="$1" nodes n id h dmname own pid ns f kind target num path map
  declare -A by_id=() by_num=() seen_ns=()
  nodes="$(tarkin_disk_nodes "$dev")" || { printf 'error\tcannot read %s/block/%s\n' "$TARKIN_SYS" "$(basename "$dev")"; return 0; }
  map=""
  while read -r n id; do
    by_id[$id]="$n"
    by_num[$(tarkin_devnum "$id")]="$n"
    map+="$n $id $(tarkin_devnum "$id") "
  done <<<"$nodes"

  while read -r n id; do
    if [[ "$n" == "$(basename "$dev")" ]]; then f="$TARKIN_SYS/block/$n/holders"; else f="$TARKIN_SYS/block/$(basename "$dev")/$n/holders"; fi
    for h in "$f"/*; do
      [[ -e "$h" || -L "$h" ]] || continue
      h="$(basename "$h")"
      dmname="$(cat "$TARKIN_SYS/block/$h/dm/name" 2>/dev/null || true)"
      printf 'holder\t/dev/%s is used by /dev/%s%s (device-mapper, LVM or RAID)\n' "$n" "$h" "${dmname:+ ($dmname)}"
    done
  done <<<"$nodes"

  if [[ -r "$TARKIN_PROC/swaps" ]]; then
    while read -r path _; do
      [[ -n "$path" && "$path" != Filename ]] || continue
      path="${path//\\040/ }"
      if [[ "$path" == /dev/* ]]; then
        target="$(basename "$(readlink -f "$path" 2>/dev/null || echo "$path")")"
        if [[ " $(awk '{ print $1 }' <<<"$nodes" | tr '\n' ' ') " == *" $target "* ]]; then
          printf 'swap\t/dev/%s is used as swap (swapoff /dev/%s)\n' "$target" "$target"
        fi
      else
        num="$(stat -c %d -- "$path" 2>/dev/null || true)"
        if [[ -n "$num" && -n "${by_num[$num]:-}" ]]; then
          printf 'swap\tthe swap file %s is on /dev/%s (swapoff %s)\n' "$path" "${by_num[$num]}" "$path"
        fi
      fi
    done < "$TARKIN_PROC/swaps"
  fi

  own="$(readlink "$TARKIN_PROC/self/ns/mnt" 2>/dev/null || echo self)"
  for f in "$TARKIN_PROC"/[0-9]*/mountinfo; do
    [[ -r "$f" ]] || continue
    pid="$(basename "$(dirname "$f")")"
    ns="$(readlink "$TARKIN_PROC/$pid/ns/mnt" 2>/dev/null || echo "pid$pid")"
    [[ -z "${seen_ns[$ns]:-}" ]] || continue
    seen_ns[$ns]=1
    while read -r id target; do
      [[ -n "${by_id[$id]:-}" ]] || continue
      target="${target//\\040/ }"
      if [[ "$ns" == "$own" ]]; then
        printf 'mount-here\t/dev/%s is mounted on %s\n' "${by_id[$id]}" "$target"
      else
        printf 'mount-other\t/dev/%s is mounted on %s in another mount namespace (seen from process %s, %s)\n' "${by_id[$id]}" "$target" "$pid" "$(tarkin_proc_name "$pid")"
      fi
    done < <(awk '{ print $3, $5 }' "$f" 2>/dev/null)
  done

  while IFS=$'\t' read -r kind pid n; do
    [[ -r "$TARKIN_PROC/$pid/comm" ]] || continue
    case "$kind" in
      dev) printf 'open\tprocess %s (%s) has /dev/%s open\n' "$pid" "$(tarkin_proc_name "$pid")" "$n" ;;
      file) printf 'open\tprocess %s (%s) has a file open on /dev/%s\n' "$pid" "$(tarkin_proc_name "$pid")" "$n" ;;
      cwd) printf 'open\tprocess %s (%s) works in a folder on /dev/%s\n' "$pid" "$(tarkin_proc_name "$pid")" "$n" ;;
      root) printf 'open\tprocess %s (%s) runs in a chroot on /dev/%s\n' "$pid" "$(tarkin_proc_name "$pid")" "$n" ;;
      exe) printf 'open\tprocess %s (%s) runs a program from /dev/%s\n' "$pid" "$(tarkin_proc_name "$pid")" "$n" ;;
    esac
  done < <(
    {
      timeout 60 find "$TARKIN_PROC"/[0-9]*/fd -mindepth 1 -maxdepth 1 -printf 'L\t%p\t%l\n' 2>/dev/null
      timeout 60 find -L "$TARKIN_PROC"/[0-9]*/fd -mindepth 1 -maxdepth 1 -printf 'D\t%p\t%D\n' 2>/dev/null
      timeout 60 find -L "$TARKIN_PROC"/[0-9]*/cwd "$TARKIN_PROC"/[0-9]*/root "$TARKIN_PROC"/[0-9]*/exe -maxdepth 0 -printf 'D\t%p\t%D\n' 2>/dev/null
    } | awk -F '\t' -v proc="$TARKIN_PROC" -v self="$$" -v sub_pid="${BASHPID:-}" -v map="$map" '
      BEGIN {
        k = split(map, parts, " ")
        for (i = 1; i + 2 <= k; i += 3) { name[parts[i]] = 1; num[parts[i + 2]] = parts[i] }
      }
      {
        rest = substr($2, length(proc) + 2)
        split(rest, bits, "/")
        pid = bits[1]; kind = bits[2]
        if (pid == self || pid == sub_pid) next
        if ($1 == "L") {
          if (substr($3, 1, 5) != "/dev/") next
          n = substr($3, 6)
          if (n in name) print "dev\t" pid "\t" n
        } else if ($3 in num) {
          if (kind == "fd") kind = "file"
          print kind "\t" pid "\t" num[$3]
        }
      }' | sort -u
  )
  return 0
}

tarkin_is_tarkin_stick() {
  local dev="$1"
  cgpt show -i 1 -t "$dev" 2>/dev/null | grep -qi "$KERNEL_TYPE_GUID" || return 1
  [[ "$(cgpt show -i 2 -l "$dev" 2>/dev/null)" == ALARM ]] || return 1
  return 0
}

tarkin_usb_disks() {
  local d
  for d in /sys/block/sd*; do
    [[ -e "$d" ]] || continue
    [[ "$(readlink -f "$d")" == *"/usb"* ]] || continue
    printf '/dev/%s\n' "$(basename "$d")"
  done
  return 0
}

die() { echo "[-] $*" >&2; exit 1; }

ROOTFS="" ; ROOTFS_URL="" ; MALI_SRC="" ; NO_GPU=0 ; MALI_FOUND="" ; MALI_TMP="" ; DEV="" ; WIFI_SSID="${WIFI_SSID:-}" ; WIFI_PASS="${WIFI_PASS:-}" ; DRY_RUN=0
MNT="/usr/local/tarkin_nixos_root"
WORK="/var/tmp"
LOG="$WORK/tarkin-nixos-install.log"
KERNEL_TMP_DIR=""
USER_PASS=""
PASS_MIN=8
CMDLINE='console= loglevel=7 init=/sbin/init root=PARTUUID=%U/PARTNROFF=1 rootwait rw noinitrd net.ifnames=0 lsm=capability,landlock,yama,bpf cpuidle.governor=teo irqchip.gicv3_pseudo_nmi=1'
SWBIN=/nix/var/nix/profiles/system/sw/bin

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rootfs-url) ROOTFS_URL="${2:?--rootfs-url needs a URL}"; shift 2 ;;
    --rootfs)    ROOTFS="${2:?--rootfs needs a file}"; shift 2 ;;
    --wifi-ssid) WIFI_SSID="${2:?--wifi-ssid needs a name}"; shift 2 ;;
    --wifi-pass) die "Do not pass Wi-Fi passwords on the command line; the installer prompts for it." ;;
    --mali-source) MALI_SRC="${2:?--mali-source needs a file}"; shift 2 ;;
    --no-gpu)    NO_GPU=1; shift ;;
    --dry-run)   DRY_RUN=1; shift ;;
    -h|--help)
      cat <<'USAGE'
Usage: sudo bash install.sh [options] [/dev/sdX]

Options:
  --rootfs FILE       root filesystem tarball (default: search Downloads and /var/tmp)
  --wifi-ssid NAME    Wi-Fi network to configure
  --mali-source FILE  libmali shared object to copy
  --no-gpu            do not copy libmali
  --dry-run           print the plan and change nothing

Environment: CONFIRM_ERASE=/dev/sdX  TARKIN_PASSWORD_FILE=F (first line = password)
             ALLOW_NO_WIFI=1  WIFI_COUNTRY=FR  FORCE_BOARD=1
USAGE
      exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *)  [[ -z "$DEV" ]] || die "Unknown argument: $1"; DEV="$1"; shift ;;
  esac
done

[[ $EUID -eq 0 ]] || die "Run as root, in VT2:  sudo bash install.sh"
command -v rootdev >/dev/null 2>&1 || die "rootdev not found: run this on the Chromebook, in ChromeOS Developer Mode (VT2)."

cleanup() {
  local rc=$?
  for d in tmp dev sys proc; do mountpoint -q "$MNT/$d" 2>/dev/null && umount "$MNT/$d" 2>/dev/null || true; done
  mountpoint -q "$MNT" 2>/dev/null && umount "$MNT" 2>/dev/null || true
  rmdir "$MNT" 2>/dev/null || true
  [[ -z "$KERNEL_TMP_DIR" ]] || rm -rf "$KERNEL_TMP_DIR"
  [[ -z "$MALI_TMP" ]] || rm -rf "$MALI_TMP"
  if (( rc != 0 )); then echo "[-] Stopped (exit $rc). Fix the cause and run the same command again. Log: $LOG" >&2; fi
}
trap cleanup EXIT
trap 'echo "[-] Error on line $LINENO: $BASH_COMMAND" >&2' ERR

echo "=== NixOS for the ASUS Chromebook CM1406 (google,tarkin, MT8189) ==="
(( DRY_RUN )) && echo "=== DRY RUN: no disk changes; downloads and temporary files may be written under /var/tmp ==="

if [[ "${FORCE_BOARD:-0}" != 1 ]]; then
  compat="$(tr '\0' ' ' 2>/dev/null < /proc/device-tree/compatible || true)"
  [[ "$compat" == *google,tarkin* ]] || die "This is not a google,tarkin board (compatible: ${compat:-unreadable}). FORCE_BOARD=1 overrides."
fi
for c in cgpt futility blockdev mkfs.ext4 bsdtar sha256sum blkid dd findmnt mountpoint chroot crossystem unshare awk od curl mknod find sort; do
  command -v "$c" >/dev/null 2>&1 || die "Required command is missing: $c"
done
KB=/usr/share/vboot/devkeys/kernel.keyblock
SK=/usr/share/vboot/devkeys/kernel_data_key.vbprivk
[[ -f "$KB" && -f "$SK" ]] || die "ChromeOS developer signing keys are missing ($KB, $SK)."

running_disk="$(rootdev -s -d)"; running_root="$(rootdev -s)"
root_num="${running_root##*[!0-9]}"
[[ "$root_num" == 3 || "$root_num" == 5 ]] || die "Unexpected ChromeOS root partition: $running_root (expected p3 or p5)."
part_kern="$(tarkin_part "$running_disk" $((root_num - 1)))"
[[ -b "$part_kern" ]] || die "Active ChromeOS kernel partition not found: $part_kern"
KVER="$(uname -r)"
[[ -d "/lib/modules/$KVER" ]] || die "ChromeOS kernel modules not found in /lib/modules/$KVER."
[[ -d /lib/firmware ]]        || die "ChromeOS firmware directory /lib/firmware not found."

if [[ -z "$DEV" ]]; then
  mapfile -t disks < <(tarkin_usb_disks)
  (( ${#disks[@]} > 0 )) || die "No USB stick detected. Replug it, wait 5 seconds, try another port."
  echo "USB drives:"; for d in "${disks[@]}"; do printf '   %-10s %s %s\n' "$d" "$(lsblk -dno SIZE "$d" 2>/dev/null)" "$(lsblk -dno MODEL "$d" 2>/dev/null)"; done
  read -r -p "Device to ERASE [${disks[0]}]: " DEV
  DEV="${DEV:-${disks[0]}}"
  [[ "$DEV" == /dev/* ]] || DEV="/dev/$DEV"
fi
[[ -b "$DEV" ]] || die "Target is not a block device: $DEV"
safe_why="$(tarkin_is_safe_usb_disk "$DEV" 2>&1)" || die "Refusing $DEV: $safe_why"
part1="$(tarkin_part "$DEV" 1)"; part2="$(tarkin_part "$DEV" 2)"

REL_URL="https://github.com/codebutnotnerd/boot-nixos-on-cm1406/releases/download/v2026.12.12"
REL_NAME="nixos-cm1406-plasma-fr-rootfs.tar.gz"
if [[ -z "$ROOTFS" && -z "$ROOTFS_URL" ]]; then
  for dir in /var/tmp /home/chronos/user/MyFiles/Downloads /home/chronos/user/Downloads /home/chronos/u-*/MyFiles/Downloads /home/chronos/u-*/Downloads "$REPO_ROOT"; do
    for f in "$dir"/nixos-cm1406*rootfs*.tar.gz "$dir"/nixos-cm1406*rootfs*.zip "$dir"/*rootfs*.zip "$dir"/*rootfs*.tar.gz.part-aa; do
      [[ -f "$f" ]] && { ROOTFS="$f"; break 2; }
    done
  done
fi
if [[ -z "$ROOTFS" ]]; then
  mkdir -p /var/tmp
  if [[ -n "$ROOTFS_URL" ]]; then
    ROOTFS="/var/tmp/$(basename "${ROOTFS_URL%%\?*}")"
    echo "== Downloading $ROOTFS_URL to $ROOTFS"
    curl -fL --retry 3 -C - -o "$ROOTFS" "$ROOTFS_URL" || die "Download failed."
  else
    echo "== No local rootfs, downloading it to /var/tmp"
    free_kb="$(df -Pk /var/tmp | awk 'NR==2 {print $4}')"
    (( free_kb >= 7340032 )) || die "Only $((free_kb / 1024)) MiB free in /var/tmp; the download and the joined file need about 7 GiB. Free some space or use --rootfs with a file on a USB drive."
    for f in "$REL_NAME.part-aa" "$REL_NAME.part-ab" "$REL_NAME.parts.sha256" "$REL_NAME.sha256"; do
      curl -fL --retry 3 -C - -o "/var/tmp/$f" "$REL_URL/$f" || die "Download failed: $f"
    done
    ( cd /var/tmp && sha256sum -c "$REL_NAME.parts.sha256" >/dev/null ) || die "Checksum mismatch on the downloaded pieces."
    ROOTFS="/var/tmp/$REL_NAME.part-aa"
  fi
fi
if [[ "$ROOTFS" == *.part-aa ]]; then
  base="${ROOTFS%.part-aa}"; echo "== Joining the pieces"
  cat "$base".part-* > "$WORK/$(basename "$base")" || die "Cannot join the pieces."
  if [[ -f "$base.sha256" ]]; then
    sha_target="$WORK/$(basename "$base").sha256"
    [[ "$base.sha256" -ef "$sha_target" ]] || cp -- "$base.sha256" "$sha_target"
  fi
  ROOTFS="$WORK/$(basename "$base")"
fi
if [[ "$(head -c 2 "$ROOTFS")" == "PK" ]]; then
  ART="$WORK/nixos-cm1406-artifact"; rm -rf "$ART"; mkdir -p "$ART"
  echo "== Unpacking artifact $ROOTFS"
  bsdtar -xf "$ROOTFS" -C "$ART" || die "Cannot unpack $ROOTFS"
  ROOTFS="$(find "$ART" -name '*.tar.gz' | head -n 1)"
  if [[ -z "$ROOTFS" ]]; then
    first="$(find "$ART" -name '*.tar.gz.part-*' | sort | head -n 1)"
    [[ -n "$first" ]] || die "No rootfs inside the artifact."
    ROOTFS="${first%.part-*}"
    echo "== Joining the pieces"
    cat "$ROOTFS".part-* > "$ROOTFS" || die "Cannot join the pieces (disk full?)."
    rm -f "$ROOTFS".part-*
  fi
fi
echo "== Checking the tarball ($ROOTFS)..."
if [[ -f "$ROOTFS.sha256" ]]; then
  ( cd "$(dirname "$ROOTFS")" && sha256sum -c "$(basename "$ROOTFS").sha256" >/dev/null ) || die "Checksum mismatch: the tarball is damaged or incomplete."
else
  echo "   no .sha256 beside it: checking that the archive reads to the end"
  gzip -t "$ROOTFS" || die "The tarball is damaged or incomplete."
fi
KEYMAP="$(bsdtar -xOqf "$ROOTFS" var/lib/tarkin/keymap 2>/dev/null | head -n 1 || true)"
[[ "$KEYMAP" =~ ^[a-z0-9_+-]{2,20}$ ]] || die "The tarball has no valid var/lib/tarkin/keymap (was it made by scripts/build-nixos-rootfs.sh?)."
echo "   keyboard layout of this system: $KEYMAP"

elf_aarch64_dso() {
  local f="$1" h
  [[ -f "$f" && -r "$f" ]] || return 1
  (( $(stat -Lc %s -- "$f") >= 1048576 )) || return 1
  h="$(od -An -tx1 -v -N 20 -- "$f" 2>/dev/null | tr -d ' \n')"
  [[ "$h" == 7f454c460201* && "${h:32:4}" == 0300 && "${h:36:4}" == b700 ]]
}
scan_dirs_for_mali() {
  local root="${1%/}" d r f; shift
  MALI_FOUND=""
  for d in "$@"; do
    [[ -d "$d" ]] || continue
    r="$(readlink -f -- "$d")" || continue
    case "$r" in "$root"/*|"$root") ;; *) continue ;; esac
    while IFS= read -r -d '' f; do
      if elf_aarch64_dso "$f"; then MALI_FOUND="$f"; return 0; fi
    done < <(find -P "$r" -maxdepth 1 -type f -name 'libmali.so*' -print0 2>/dev/null | LC_ALL=C sort -zr)
  done
  return 1
}
find_mali_in_other_root() {
  local out="$1" label dev fs opts n
  command -v lsblk >/dev/null 2>&1 || return 1
  for label in ROOT-A ROOT-B; do
    dev="$(lsblk -rpn -o PATH,PARTLABEL 2>/dev/null | awk -v l="$label" '$2 == l { print $1 }')"
    n="$(wc -w <<<"$dev")"
    [[ "$n" == 1 ]] || { echo "   $label: found $n devices; skipped." >&2; continue; }
    dev="$(readlink -f -- "$dev")"
    [[ -b "$dev" && "$dev" != "$running_root" ]] || continue
    findmnt -rn -S "$dev" >/dev/null 2>&1 && continue
    fs="$(blkid -p -s TYPE -o value "$dev" 2>/dev/null)" || continue
    case "$fs" in ext2|ext3|ext4) opts=ro,noload ;; squashfs|erofs) opts=ro ;; *) echo "   $label: unsupported filesystem '$fs'; skipped." >&2; continue ;; esac
    if unshare --mount --propagation private bash -c "$(declare -f elf_aarch64_dso scan_dirs_for_mali)"'
      set -u
      mnt="$(mktemp -d /var/tmp/tarkin-root.XXXXXX)" || exit 1
      trap "umount \"$mnt\" 2>/dev/null; rmdir \"$mnt\" 2>/dev/null" EXIT
      mount -t "$1" -o "$2" "$3" "$mnt" || exit 1
      scan_dirs_for_mali "$mnt" "$mnt/usr/lib64" "$mnt/usr/lib" || exit 1
      cat -- "$MALI_FOUND" > "$4"
    ' _ "$fs" "$opts" "$dev" "$out" && elf_aarch64_dso "$out"; then
      MALI_FOUND="$out"; echo "   found in $label ($dev)"; return 0
    fi
    : > "$out"
  done
  return 1
}

if (( NO_GPU )); then
  echo "[i] --no-gpu: libmali is not copied; the desktop will run on the CPU."
elif [[ -n "$MALI_SRC" ]]; then
  elf_aarch64_dso "$MALI_SRC" || die "--mali-source is not an ELF64 AArch64 shared object of at least 1 MiB: $MALI_SRC"
  MALI_FOUND="$MALI_SRC"
else
  echo "== Looking for the ChromeOS libmali (Mali-G57 driver)..."
  if scan_dirs_for_mali / /usr/lib64 /usr/lib; then
    echo "   found in the running ChromeOS"
  elif (( DRY_RUN )); then
    echo "   not in the running ChromeOS (a dry run does not mount the other root partition)."
  else
    MALI_TMP="$(mktemp -d "$WORK/tarkin-mali.XXXXXX")"
    find_mali_in_other_root "$MALI_TMP/libmali.so" || true
  fi
  [[ -n "$MALI_FOUND" ]] || echo "[!] No libmali found in ChromeOS: the desktop will run on the CPU. Use --mali-source FILE to give one."
fi
if [[ -n "$MALI_FOUND" ]]; then
  echo "   libmali: $MALI_FOUND ($(stat -Lc %s -- "$MALI_FOUND") bytes, sha256 $(sha256sum -- "$MALI_FOUND" | cut -c1-16)...)"
fi

read_hidden() {
  local c LC_ALL=C
  HIDDEN_REPLY=""
  printf '%s' "$1" >&2
  while :; do
    c=""; IFS= read -r -s -n 1 c || break
    case "$c" in
      ""|$'\r'|$'\n') break ;;
      $'\x7f'|$'\b') if [[ -n "$HIDDEN_REPLY" ]]; then HIDDEN_REPLY="${HIDDEN_REPLY%?}"; printf '\b \b' >&2; fi ;;
      *) HIDDEN_REPLY+="$c"; printf '*' >&2 ;;
    esac
  done
  printf '\n' >&2
}
password_problem() {
  local p="$1" lower LC_ALL=C
  if (( ${#p} < PASS_MIN )); then echo "Too short: use at least $PASS_MIN characters."; return 0; fi
  lower="${p,,}"
  case "$lower" in *alarm*|root*|password*|motdepasse*|12345678*|azerty*|qwerty*) echo "This password is, or contains, a default or too common one."; return 0 ;; esac
  [[ "$p" =~ ^[\ -~]+$ ]] || { echo "Use plain ASCII characters only."; return 0; }
  if [[ "$KEYMAP" != us && "${TARKIN_PASSWORD_ANY_CHARS:-0}" != 1 && ! "$p" =~ ^[bcdefghijklnoprstuvxBCDEFGHIJKLNOPRSTUVX]+$ ]]; then
    echo "Only the letters b c d e f g h i j k l n o p r s t u v x (upper or lower case) are allowed: VT2 types QWERTY, the stick uses '$KEYMAP'."
    return 0
  fi
  return 1
}
read_password() {
  local p1 p2 why tries
  if [[ -n "${TARKIN_PASSWORD_FILE:-}" ]]; then
    [[ -r "$TARKIN_PASSWORD_FILE" ]] || die "TARKIN_PASSWORD_FILE: cannot read $TARKIN_PASSWORD_FILE"
    IFS= read -r p1 < "$TARKIN_PASSWORD_FILE" || true
    p1="${p1%$'\r'}"
    if why="$(password_problem "$p1")"; then die "TARKIN_PASSWORD_FILE: $why"; fi
    USER_PASS="$p1"; return 0
  fi
  [[ -t 0 ]] || die "A password for the user alarm is required and this run is not interactive (use TARKIN_PASSWORD_FILE)."
  echo; echo "== Choose the password of the user 'alarm' (sudo). Root is locked. At least $PASS_MIN characters."
  if [[ "$KEYMAP" != us ]]; then
    echo "   VT2 types QWERTY but the stick uses '$KEYMAP': use ONLY these letters: b c d e f g h i j k l n o p r s t u v x"
  fi
  for tries in 1 2 3 4 5; do
    read_hidden "Password for alarm: "; p1="$HIDDEN_REPLY"
    if why="$(password_problem "$p1")"; then echo "[!] $why"; continue; fi
    read_hidden "Same password again: "; p2="$HIDDEN_REPLY"
    [[ "$p1" == "$p2" ]] || { echo "[!] The two entries differ (${#p1} then ${#p2} characters)."; continue; }
    USER_PASS="$p1"; return 0
  done
  die "No valid password after $tries tries. Nothing was written."
}

if [[ -z "$WIFI_SSID" && "${ALLOW_NO_WIFI:-0}" != 1 && -f /var/cache/shill/default.profile ]]; then
  echo "== Reading the saved Wi-Fi network from ChromeOS..."
  prof=/var/cache/shill/default.profile
  shill_field() {
    awk -v want="$1" '
      /^\[/ { if (found) exit; sec = ($0 ~ /^\[wifi_/); name = ""; pass = ""; next }
      sec && /^Name=/ { name = substr($0, 6); found = 1 }
      sec && /^WiFi\.Passphrase=/ { pass = substr($0, 17) }
      END { if (found) print (want == "name" ? name : pass) }' "$prof"
  }
  WIFI_SSID="$(shill_field name)"
  psk="$(shill_field pass)"
  case "$psk" in rot47:*) psk="$(printf '%s' "${psk#rot47:}" | tr '!-~' 'P-~!-O')";; esac
  WIFI_PASS="$psk"
  [[ -z "$WIFI_SSID" ]] || echo "   Using the first saved network: '$WIFI_SSID' (another one: --wifi-ssid NAME)."
fi
if [[ -n "$WIFI_SSID" && -z "$WIFI_PASS" ]] && (( ! DRY_RUN )); then
  [[ -t 0 ]] || die "No Wi-Fi passphrase available for '$WIFI_SSID'."
  read_hidden "Wi-Fi passphrase for '$WIFI_SSID': "; WIFI_PASS="$HIDDEN_REPLY"
fi
if [[ -n "$WIFI_SSID" ]] && (( ! DRY_RUN )); then
  [[ "$WIFI_SSID" != *$'\n'* && "$WIFI_SSID" != *$'\r'* ]] || die "SSIDs containing line breaks are not supported."
  (( ${#WIFI_PASS} >= 8 && ${#WIFI_PASS} <= 63 )) || die "Only WPA2-PSK passphrases (8-63 characters) are supported."
  [[ -z "${WIFI_COUNTRY:-}" || "$WIFI_COUNTRY" =~ ^[A-Z]{2}$ ]] || die "WIFI_COUNTRY must be two capital letters, e.g. FR."
fi
[[ -n "$WIFI_SSID" ]] || echo "[i] No Wi-Fi configured: after booting use  sudo tarkin-wifi \"NetworkName\""

settle() { udevadm settle --timeout=15 2>/dev/null || sleep 2; }
busy_list() { tarkin_stick_blockers "$DEV" 2>/dev/null || true; }
unmount_all() {
  local p _
  for p in "$DEV"?*; do
    [[ -b "$p" ]] || continue
    for _ in 1 2 3; do
      findmnt -rn -S "$p" >/dev/null 2>&1 || break
      umount "$p" 2>/dev/null || { command -v udisksctl >/dev/null 2>&1 && udisksctl unmount -b "$p" >/dev/null 2>&1; } || sleep 1
    done
  done
  return 0
}
release_stick() {
  local b _
  for _ in 1 2 3 4 5; do
    unmount_all; settle
    b="$(busy_list | grep -v -e '^$' || true)"
    [[ -z "$b" ]] && return 0
    sleep 2
  done
  { echo "[-] $DEV is in use, so it was not $1. What uses it:"; printf '%s\n' "$b" | cut -f2- | sed 's/^/      - /'
    echo "    Close those programs, eject the stick in the Files app (or replug it without opening Files), then run this again."; } >&2
  exit 1
}

if (( DRY_RUN )); then
  echo
  echo "== Plan for $DEV (dry run):"
  echo "   do  re-sign the running ChromeOS kernel ($part_kern, $KVER) with the developer keys"
  echo "   do  turn USB boot on (now: $(tarkin_usb_boot_state 2>/dev/null || echo unknown))"
  echo "   do  partition $DEV (ChromeOS GPT: p1 kernel, p2 root) - ERASES the stick"
  echo "   do  format $part2 as ext4 (label NIXOS) and extract $ROOTFS"
  echo "   do  copy the ChromeOS kernel modules and firmware ($KVER)"
  echo "   do  write the password hash of alarm and the Wi-Fi settings (${WIFI_SSID:-no Wi-Fi network})"
  echo "   do  copy libmali to /var/lib/tarkin/libmali-chromeos.so (${MALI_FOUND:-none found: CPU rendering})"
  echo "   do  write and verify the signed kernel on $part1"
  echo "== Dry run finished; no USB, partition, kernel or NixOS system changes were made."
  exit 0
fi

read_password
echo "Target USB device : $DEV"
echo "Stock kernel      : $part_kern ($KVER)"
echo "WARNING: all data on $DEV will be erased."
if [[ "${CONFIRM_ERASE:-}" != "$DEV" ]]; then
  [[ -t 0 ]] || die "Non-interactive run refused. Set CONFIRM_ERASE='$DEV' to confirm."
  read -r -p "Type '$DEV' to continue: " confirmation
  [[ "$confirmation" == "$DEV" ]] || die "Confirmation did not match; aborting."
fi
exec > >(tee -a "$LOG") 2>&1

echo "== Repacking the stock kernel with the developer keys (flags 0: 0x1 froze this board)..."
KERNEL_TMP_DIR="$(mktemp -d "$WORK/tarkin-kernel.XXXXXX")"
dd if="$part_kern" of="$KERNEL_TMP_DIR/stock.bin" bs=1M status=none
printf '%s\n' "$CMDLINE" > "$KERNEL_TMP_DIR/cmdline"
futility vbutil_kernel --repack "$KERNEL_TMP_DIR/kernel.bin" --oldblob "$KERNEL_TMP_DIR/stock.bin" \
  --keyblock "$KB" --signprivate "$SK" --config "$KERNEL_TMP_DIR/cmdline" --flags 0
futility vbutil_kernel --verify "$KERNEL_TMP_DIR/kernel.bin"
(( $(stat -c %s "$KERNEL_TMP_DIR/kernel.bin") <= 64 * 1024 * 1024 )) || die "Signed kernel exceeds the 64 MiB kernel partition."

echo "== Enabling developer-mode USB boot..."
tarkin_enable_usb_boot || die "crossystem did not enable USB boot of developer-signed kernels."

echo "== Unmounting existing partitions on $DEV..."
release_stick "partitioned or formatted"

echo "== Partitioning $DEV (ChromeOS GPT: p1 kernel, p2 root)..."
total_sectors="$(blockdev --getsz "$DEV")"
(( total_sectors > 139264 + 6 * 2097152 )) || die "USB device is too small (NixOS needs 8 GiB or more, 16 GiB is comfortable)."
for p in "$TARKIN_SYS/block/$(basename "$DEV")/$(basename "$DEV")"*; do
  start="$(cat "$p/start" 2>/dev/null || true)"
  [[ "$start" =~ ^[0-9]+$ ]] || continue
  dd if=/dev/zero of="$DEV" bs=512 seek="$start" count=8192 conv=notrunc,fsync status=none 2>/dev/null || true
done
dd if=/dev/zero of="$DEV" bs=512 seek=139264 count=8192 conv=notrunc,fsync status=none
cgpt create "$DEV"
cgpt boot -p "$DEV"
cgpt add -i 1 -t kernel -b 8192 -s 131072 -l KERN-A -S 1 -T 1 -P 15 "$DEV"
expected2=$((total_sectors - 139264 - 2048))
cgpt add -i 2 -t data -b 139264 -s "$expected2" -l ALARM "$DEV"
size2=0
for _ in 1 2 3 4 5; do
  sync; blockdev --flushbufs "$DEV" 2>/dev/null || true
  { command -v partx >/dev/null 2>&1 && partx -u "$DEV" 2>/dev/null; } || { command -v partprobe >/dev/null 2>&1 && partprobe "$DEV" 2>/dev/null; } || blockdev --rereadpt "$DEV" 2>/dev/null || true
  settle
  size2="$(blockdev --getsz "$part2" 2>/dev/null || echo 0)"
  (( size2 >= expected2 - 4096 )) && break
  unmount_all; sleep 2
done
cgpt show "$DEV"
[[ -b "$part1" && -b "$part2" ]] || die "Partition device nodes did not appear for $DEV. Replug the stick (without opening Files) and run again."
(( size2 >= expected2 - 4096 )) || die "The kernel still sees the OLD partition table. Replug the stick (without opening Files) and run again."

echo "== Formatting $part2 as ext4 (label NIXOS)..."
release_stick "formatted"
mkfs.ext4 -F -L NIXOS "$part2"
mkdir -p "$MNT"
mount "$part2" "$MNT"

echo "== Extracting the NixOS root filesystem (several minutes)..."
bsdtar -xpf "$ROOTFS" -C "$MNT"
sync
sys_link="$(readlink "$MNT/nix/var/nix/profiles/system-1-link")"; [[ "$sys_link" == /nix/store/* && -x "$MNT$sys_link/init" ]] || die "After extraction there is no bootable NixOS system under /nix/store (profiles/system-1-link: ${sys_link:-missing})."
[[ -s "$MNT/nix-path-registration" ]] || die "After extraction there is no /nix-path-registration."
avail_kb="$(df -Pk "$MNT" | awk 'NR==2 {print $4}')"
(( avail_kb >= 1048576 )) || die "Only $((avail_kb / 1024)) MiB free after extraction; use a larger stick."
mkdir -p "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/run" "$MNT/tmp"
[[ -e "$MNT/dev/console" ]] || mknod -m 600 "$MNT/dev/console" c 5 1
[[ -e "$MNT/dev/null" ]]    || mknod -m 666 "$MNT/dev/null" c 1 3
sync

echo "== Copying ChromeOS kernel modules ($KVER) and firmware..."
mkdir -p "$MNT/usr/lib/modules" "$MNT/usr/lib/firmware/updates"
cp -a "/lib/modules/$KVER" "$MNT/usr/lib/modules/"
find "$MNT/usr/lib/modules/$KVER" -name '*.ko.gz' -type f -exec gzip -df {} +
find "$MNT/usr/lib/modules/$KVER" -name '*.ko.xz' -type f -exec xz -df {} + 2>/dev/null || true
if command -v depmod >/dev/null 2>&1; then depmod -b "$MNT/usr" -a "$KVER"; else echo "   [i] depmod not found: the module index is rebuilt at first boot."; fi
cp -a /lib/firmware/. "$MNT/usr/lib/firmware/updates/"
find "$MNT/usr/lib/firmware/updates" -type f -name '*.xz' -exec xz -df {} + 2>/dev/null || true
find "$MNT/usr/lib/firmware/updates" -type f -name '*.zst' -exec zstd -dfq --rm {} + 2>/dev/null || true
FW_DIR="$MNT/usr/lib/firmware/updates/mediatek/mt7925"
mkdir -p "$FW_DIR"
FW_URL="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek/mt7925"
for blob in WIFI_MT7925_PATCH_MCU_1_1_hdr.bin WIFI_RAM_CODE_MT7925_1_1.bin BT_RAM_CODE_MT7925_1_1_hdr.bin; do
  if [[ ! -s "$FW_DIR/$blob" ]]; then
    echo "   [!] $blob missing from ChromeOS, downloading..."
    curl --fail --location --show-error --connect-timeout 20 --retry 3 --max-time 90 "$FW_URL/$blob" -o "$FW_DIR/$blob" \
      || { rm -f "$FW_DIR/$blob"; echo "   [!] $blob unavailable: Wi-Fi may not come up." >&2; }
  fi
done
sync

in_chroot() {
  unshare --mount --pid --fork --propagation private bash -c '
    set -e
    M="$1"; shift
    mount -t proc proc "$M/proc"
    mount --rbind /sys "$M/sys"; mount -o remount,bind,ro "$M/sys" 2>/dev/null || true
    mount --rbind /dev "$M/dev"
    mount -t tmpfs tmpfs "$M/tmp"
    exec chroot "$M" '"$SWBIN"'/env -i PATH='"$SWBIN"' HOME=/root TERM=dumb LANG=C "$@"
  ' _ "$MNT" "$@"
}

mkdir -p "$MNT/var/lib/tarkin"
if [[ -n "$MALI_FOUND" ]]; then
  echo "== Copying libmali to the stick (prepared at boot by tarkin-mali-setup)..."
  install -m 644 "$MALI_FOUND" "$MNT/var/lib/tarkin/libmali-chromeos.so"
  sync
  [[ "$(sha256sum < "$MALI_FOUND")" == "$(sha256sum < "$MNT/var/lib/tarkin/libmali-chromeos.so")" ]] || die "libmali was not copied completely to the stick."
  echo "   /var/lib/tarkin/libmali-chromeos.so"
fi
echo "== Setting the password of alarm..."
hash="$(printf '%s\n' "$USER_PASS" | in_chroot mkpasswd -m sha-512 -s 2>/dev/null || true)"
if [[ ! "$hash" =~ ^\$6\$ ]]; then
  hash="$(printf '%s\n' "$USER_PASS" | openssl passwd -6 -stdin 2>/dev/null || true)"
fi
[[ "$hash" =~ ^\$6\$[^:[:space:]]+$ ]] || die "Could not hash the password (neither mkpasswd in the stick nor openssl in ChromeOS worked)."
( umask 077; printf '%s\n' "$hash" > "$MNT/var/lib/tarkin/alarm.hash" )
USER_PASS=""; hash=""
echo "   Password hash stored in /var/lib/tarkin/alarm.hash (root is locked, sudo works for alarm)."

if [[ -n "$WIFI_SSID" ]]; then
  echo "== Configuring Wi-Fi for '$WIFI_SSID'..."
  WPA_CONF="$MNT/var/lib/tarkin/wpa_supplicant.conf"
  hashed="$(printf '%s\n' "$WIFI_PASS" | in_chroot wpa_passphrase "$WIFI_SSID" 2>/dev/null | sed -n 's/^[[:space:]]*psk=\([0-9a-f]\{64\}\)$/\1/p' || true)"
  ( umask 077
    {
      echo "ctrl_interface=/run/wpa_supplicant"
      echo "update_config=1"
      [[ -z "${WIFI_COUNTRY:-}" ]] || echo "country=$WIFI_COUNTRY"
      echo "network={"
      echo "  ssid=$(printf '%s' "$WIFI_SSID" | od -An -tx1 -v | tr -d ' \n')"
      if [[ "$hashed" =~ ^[0-9a-f]{64}$ ]]; then echo "  psk=$hashed"; else echo "  psk=\"$WIFI_PASS\""; fi
      echo "  key_mgmt=WPA-PSK"
      echo "}"
    } > "$WPA_CONF" )
  chmod 600 "$WPA_CONF"
  [[ "$hashed" =~ ^[0-9a-f]{64}$ ]] && echo "   Wi-Fi passphrase stored as a hashed PSK." \
    || echo "   [!] Could not hash the passphrase; it stays in the root-only (0600) file."
  WIFI_PASS=""
fi
sync

echo "== Writing the signed kernel to $part1..."
dd if="$KERNEL_TMP_DIR/kernel.bin" of="$part1" bs=1M conv=fsync status=progress
sync
ksize="$(stat -c %s "$KERNEL_TMP_DIR/kernel.bin")"
dd if="$part1" of="$KERNEL_TMP_DIR/readback.bin" bs=1M count=$(( (ksize + 1048575) / 1048576 )) status=none
head -c "$ksize" "$KERNEL_TMP_DIR/readback.bin" > "$KERNEL_TMP_DIR/readback.trim"
[[ "$(md5sum < "$KERNEL_TMP_DIR/readback.trim" | awk '{print $1}')" == "$(md5sum < "$KERNEL_TMP_DIR/kernel.bin" | awk '{print $1}')" ]] \
  || die "The kernel read back from $part1 differs from what was written. Try another USB port or stick."
futility vbutil_kernel --verify "$KERNEL_TMP_DIR/readback.trim" >/dev/null || die "The kernel on $part1 does not verify."
cgpt add -i 1 -S 1 -T 1 -P 15 "$DEV"
cgpt show "$DEV"
sync

cat <<DONE

[+] The NixOS stick is ready.
    1. Power off, plug the stick in, power on. At "OS verification is OFF" press Ctrl+U (or choose "Boot from external disk").
    2. The first boot loads the Nix database, then shows the on-screen terminal. Log in as alarm on a text console
       with Ctrl+Alt+F2 if needed; sudo works.
    3. GPU: $( [[ -n "$MALI_FOUND" ]] && echo 'libmali is on the stick; tarkin-mali-setup prepares it at the first boot (probes, about a minute). Check: tarkin-gpu-check' || echo 'no libmali was copied, the desktop runs on the CPU (see --mali-source)')
    4. Boot problems: from ChromeOS VT2, sudo bash install.sh $DEV (run again)   (reads /sys/fs/pstore afterwards).
DONE
