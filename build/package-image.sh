#!/usr/bin/env bash
# package-image.sh — P2b Phase 4: turn a built Bliss vanilla output into a
# preinstalled disk image shipped as compressed qcow2 (.qcow2.zst) +
# SHA-256, target <1GB download, booting straight to the Android desktop
# (no manual ISO install). See docs/P2B-PLAN.md.
#
# STATUS: skeleton prepared before the build server exists. The disk
# layout step (offline install of system/data into a GPT disk) must be
# validated against the first real vanilla build output; until then this
# script's --dry-run prints the exact plan and the real path fails
# clearly on missing inputs/tools instead of producing a broken image.
#
# Usage:
#   build/package-image.sh [--dry-run] --product-dir DIR --out-dir DIR
#                          [--disk-gb 8] [--name android-simulator-lite-12]
set -euo pipefail

PRODUCT_DIR=""; OUT_DIR=""; DISK_GB=8; NAME="android-simulator-lite-12"; DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --product-dir) PRODUCT_DIR="$2"; shift ;;
    --out-dir) OUT_DIR="$2"; shift ;;
    --disk-gb) DISK_GB="$2"; shift ;;
    --name) NAME="$2"; shift ;;
    -h|--help) grep '^#' "$0" | head -20; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
run() {
  if [ "$DRY_RUN" = 1 ]; then say "[dry-run] $*"; else say "+ $*"; "$@"; fi
}

[ -n "$PRODUCT_DIR" ] || PRODUCT_DIR="out/target/product/x86_64"
[ -n "$OUT_DIR" ] || OUT_DIR="dist-image"
RAW="$OUT_DIR/$NAME.raw"
QCOW2="$OUT_DIR/$NAME.qcow2"
ZST="$OUT_DIR/$NAME.qcow2.zst"

say "== Package preinstalled image =="
say "Product dir : $PRODUCT_DIR"
say "Output      : $ZST (disk ${DISK_GB}GB, target download <1GB)"

if [ "$DRY_RUN" = 1 ]; then
  say "[dry-run] check inputs: $PRODUCT_DIR/{system.img,vendor.img,boot.img,ramdisk.img,kernel}"
  say "[dry-run] create GPT disk $RAW (${DISK_GB}GB): ESP/boot + system + data partitions"
  say "[dry-run] offline-install built system into $RAW (layout TBD vs first real build)"
  say "[dry-run] qemu-img convert -f raw -O qcow2 -c $RAW $QCOW2"
  say "[dry-run] zstd -19 --long -f $QCOW2 -o $ZST"
  say "[dry-run] sha256sum $ZST > $ZST.sha256; size report vs 1GB budget"
  say "Dry run complete; nothing was touched."
  exit 0
fi

command -v qemu-img >/dev/null 2>&1 || die "qemu-img not found; install qemu-utils (or use the project's portable QEMU)"
command -v zstd >/dev/null 2>&1 || die "zstd not found; install zstd"
[ -d "$PRODUCT_DIR" ] || die "product dir not found: $PRODUCT_DIR (run build/build-image.sh first)"
for f in system.img boot.img; do
  [ -f "$PRODUCT_DIR/$f" ] || die "missing build output: $PRODUCT_DIR/$f"
done

mkdir -p "$OUT_DIR"
# TODO(P2b Phase 4, needs first real build): create the GPT disk and
# offline-install system/data partitions here. The exact partition layout
# and bootloader entries must match what the vanilla build produces
# (compare with a manual ISO install's disk), then boot-test in QEMU
# before this path is trusted. Failing loudly until then is deliberate.
die "disk layout step not implemented yet — validate against first vanilla build (docs/P2B-PLAN.md Phase 4)"

# Intended final steps once the layout above exists:
#   qemu-img convert -f raw -O qcow2 -c "$RAW" "$QCOW2"
#   zstd -19 --long -f "$QCOW2" -o "$ZST"
#   sha256sum "$ZST" > "$ZST.sha256"
#   du -h "$ZST"; fail if >= 1GB budget
