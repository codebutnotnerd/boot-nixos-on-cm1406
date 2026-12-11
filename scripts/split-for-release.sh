#!/usr/bin/env bash
set -euo pipefail
die() { echo "[-] $*" >&2; exit 1; }

IN="${1:?Usage: split-for-release.sh ROOTFS.tar.gz [OUTDIR]}"
[[ -f "$IN" && -f "$IN.sha256" ]] || die "Need $IN and $IN.sha256 (made by build-nixos-rootfs.sh)."
OUTDIR="${2:-$(dirname "$IN")}"
mkdir -p "$OUTDIR"
base="$(basename "$IN")"
PART_SIZE="${PART_SIZE:-1900M}"

( cd "$(dirname "$IN")" && sha256sum -c "$base.sha256" >/dev/null ) || die "Checksum of $IN does not match."
[[ "$OUTDIR" -ef "$(dirname "$IN")" ]] || cp -f "$IN.sha256" "$OUTDIR/"
split -b "$PART_SIZE" "$IN" "$OUTDIR/$base.part-"
rm -f "$IN"
( cd "$OUTDIR" && sha256sum "$base".part-* > "$base.parts.sha256" )
ls -lh "$OUTDIR"
