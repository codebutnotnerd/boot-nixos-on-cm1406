#!/usr/bin/env bash
set -euo pipefail

die() { echo "[-] $*" >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$HERE/nixos-cm1406-rootfs.tar.gz}"

[[ "$(uname -m)" == aarch64 ]] || [[ "${ALLOW_NON_AARCH64:-0}" == 1 ]] \
  || die "This must run on aarch64 (Crostini on the CM1406 is). Set ALLOW_NON_AARCH64=1 only if you have binfmt/qemu emulation."
for c in nix nix-store tar gzip sha256sum mktemp; do command -v "$c" >/dev/null || die "Missing command: $c"; done

NIX=(nix --extra-experimental-features "nix-command flakes")
REF="path:$HERE"
ATTR="nixosConfigurations.cm1406.config"

echo "== Building the system (first run downloads a lot from cache.nixos.org)..."
top="$("${NIX[@]}" build --no-link --print-out-paths "$REF#$ATTR.system.build.toplevel")"
[[ -d "$top" && -x "$top/init" ]] || die "The build did not produce a bootable system at $top (no init)."
keymap="$("${NIX[@]}" eval --raw "$REF#$ATTR.tarkin.keymap")"
[[ "$keymap" =~ ^[a-z0-9_+-]{2,20}$ ]] || die "Unexpected keymap: $keymap"
echo "   system : $top"
echo "   keymap : $keymap"

paths="$(mktemp)"; stage="$(mktemp -d)"
trap 'rm -rf "$paths" "$stage"' EXIT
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
tar -C "$HERE" -cf - flake.nix $([[ -f "$HERE/flake.lock" ]] && echo flake.lock) nixos | tar -C "$stage/etc/nixos-cm1406" -xf -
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
echo "    then in VT2:  sudo bash install/install-nixos.sh"
