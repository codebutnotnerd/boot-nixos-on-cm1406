#!/usr/bin/env bash
# Cut a rootfs tarball into pieces below GitHub's 2 GiB limit per release asset.
# Usage: bash scripts/split-for-release.sh ROOTFS.tar.gz [OUTDIR]
# Produces in OUTDIR (default: next to the tarball):
#   ROOTFS.tar.gz.part-aa, .part-ab, ...   the pieces
#   ROOTFS.tar.gz.sha256                   checksum of the whole tarball (as install-nixos.sh expects it)
#   ROOTFS.tar.gz.parts.sha256             checksums of the pieces
# The original tarball is removed to save disk space (CI runners are small).
# Rebuild it with:  cat ROOTFS.tar.gz.part-* > ROOTFS.tar.gz
set -euo pipefail
die() { echo "[-] $*" >&2; exit 1; }

IN="${1:?Usage: split-for-release.sh ROOTFS.tar.gz [OUTDIR]}"
[[ -f "$IN" && -f "$IN.sha256" ]] || die "Need $IN and $IN.sha256 (made by build-nixos-rootfs.sh)."
OUTDIR="${2:-$(dirname "$IN")}"
mkdir -p "$OUTDIR"
base="$(basename "$IN")"
PART_SIZE="${PART_SIZE:-1900M}"   # under 2 GiB, GitHub's per-asset limit

( cd "$(dirname "$IN")" && sha256sum -c "$base.sha256" >/dev/null ) || die "Checksum of $IN does not match."
[[ "$OUTDIR" -ef "$(dirname "$IN")" ]] || cp -f "$IN.sha256" "$OUTDIR/"
split -b "$PART_SIZE" "$IN" "$OUTDIR/$base.part-"
rm -f "$IN"
( cd "$OUTDIR" && sha256sum "$base".part-* > "$base.parts.sha256" )
ls -lh "$OUTDIR"
