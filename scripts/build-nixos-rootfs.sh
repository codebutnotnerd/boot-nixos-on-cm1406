#!/usr/bin/env bash
set -euo pipefail

die() { echo "[-] $*" >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

OUT="" ; DESKTOP="" ; KEYMAP=""
usage() {
  cat <<'USAGE'
Usage: bash scripts/build-nixos-rootfs.sh [--desktop D --keymap K] [OUTPUT.tar.gz]

  --desktop D   none | hyprland | niri | kwin | plasma   (overrides nixos/configuration.nix)
  --keymap K    keyboard layout, e.g. fr, us, de          (overrides nixos/configuration.nix)
  OUTPUT        default: nixos-cm1406-rootfs.tar.gz, or nixos-cm1406-D-K-rootfs.tar.gz with a variant

--desktop and --keymap go together. Without them the build uses nixos/configuration.nix as it is.
USAGE
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --desktop) DESKTOP="${2:?--desktop needs a value}"; shift 2 ;;
    --keymap)  KEYMAP="${2:?--keymap needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *)  [[ -z "$OUT" ]] || die "Unknown argument: $1"; OUT="$1"; shift ;;
  esac
done

if [[ -n "$DESKTOP$KEYMAP" ]]; then
  [[ -n "$DESKTOP" && -n "$KEYMAP" ]] || die "--desktop and --keymap must be given together."
  [[ "$DESKTOP" =~ ^(none|hyprland|niri|kwin|plasma)$ ]] || die "Unknown desktop: $DESKTOP (none, hyprland, niri, kwin, plasma)."
  [[ "$KEYMAP" =~ ^[a-z0-9_+-]{2,20}$ ]] || die "Unexpected keymap: $KEYMAP"
  OUT="${OUT:-$HERE/nixos-cm1406-$DESKTOP-$KEYMAP-rootfs.tar.gz}"
else
  OUT="${OUT:-$HERE/nixos-cm1406-rootfs.tar.gz}"
fi

[[ "$(uname -m)" == aarch64 ]] || [[ "${ALLOW_NON_AARCH64:-0}" == 1 ]] \
  || die "This must run on aarch64 (Crostini on the CM1406 is). Set ALLOW_NON_AARCH64=1 only if you have binfmt/qemu emulation."
for c in nix nix-store tar gzip sha256sum mktemp; do command -v "$c" >/dev/null || die "Missing command: $c"; done

paths="" ; stage="" ; src=""
trap 'rm -rf "$paths" "$stage" "$src"' EXIT

# Build from a clean copy of the sources: a `path:` flake would otherwise copy the whole
# directory (including any previous rootfs tarball) into the Nix store.
src="$(mktemp -d)"
tar -C "$HERE" -cf - flake.nix $([[ -f "$HERE/flake.lock" ]] && echo flake.lock) nixos | tar -C "$src" -xf -
if [[ -n "$DESKTOP" ]]; then
  cat > "$src/nixos/variant.nix" <<NIX
{ lib, ... }:
{
  tarkin.desktop = lib.mkForce "$DESKTOP";
  tarkin.keymap = lib.mkForce "$KEYMAP";
}
NIX
  echo "== Variant: desktop=$DESKTOP keymap=$KEYMAP"
fi

NIX=(nix --extra-experimental-features "nix-command flakes")
REF="path:$src"
ATTR="nixosConfigurations.cm1406.config"

echo "== Building the system (first run downloads a lot from cache.nixos.org)..."
top="$("${NIX[@]}" build --no-link --print-out-paths "$REF#$ATTR.system.build.toplevel")"
[[ -d "$top" && -x "$top/init" ]] || die "The build did not produce a bootable system at $top (no init)."
keymap="$("${NIX[@]}" eval --raw "$REF#$ATTR.tarkin.keymap")"
[[ "$keymap" =~ ^[a-z0-9_+-]{2,20}$ ]] || die "Unexpected keymap: $keymap"
echo "   system : $top"
echo "   keymap : $keymap"

paths="$(mktemp)"; stage="$(mktemp -d)"
nix-store -qR "$top" | sort -u > "$paths"
echo "   closure: $(wc -l < "$paths") store paths"

mkdir -p "$stage"/{proc,sys,dev,run,tmp,root,home,etc,sbin,boot,mnt,usr/lib,var/lib/tarkin,var/log}
mkdir -p "$stage"/nix/var/nix/{db,profiles,gcroots,temproots}
chmod 1777 "$stage/tmp"; chmod 700 "$stage/root"
ln -s usr/lib "$stage/lib"
ln -s "$top" "$stage/nix/var/nix/profiles/system-1-link"
ln -s system-1-link "$stage/nix/var/nix/profiles/system"
ln -s /nix/var/nix/profiles/system/init "$stage/sbin/init"
touch "$stage/etc/NIXOS"
mkdir -p "$stage/etc/nixos-cm1406"
tar -C "$src" -cf - flake.nix $([[ -f "$src/flake.lock" ]] && echo flake.lock) nixos | tar -C "$stage/etc/nixos-cm1406" -xf -
printf '%s\n' "$keymap" > "$stage/var/lib/tarkin/keymap"
xargs nix-store --dump-db < "$paths" > "$stage/nix-path-registration"
[[ -s "$stage/nix-path-registration" ]] || die "Empty Nix database dump."

echo "== Writing $OUT (this takes a while)..."
tops=(); for f in "$stage"/* "$stage"/.[!.]*; do [[ -e "$f" || -L "$f" ]] && tops+=("$(basename "$f")"); done
tar --numeric-owner --owner=0 --group=0 -cpf - -C "$stage" "${tops[@]}" -C / -T <(sed 's|^/||' "$paths") \
  | gzip -6 > "$OUT.tmp"
mv -f "$OUT.tmp" "$OUT"
( cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256" )

echo "[+] $OUT ($(du -h "$OUT" | cut -f1))"
echo "    Copy $(basename "$OUT") and $(basename "$OUT").sha256 to ChromeOS Downloads (Linux files > ChromeOS: drag in the Files app),"
echo "    then in VT2:  sudo bash install/install-nixos.sh --rootfs <path to that file>"
