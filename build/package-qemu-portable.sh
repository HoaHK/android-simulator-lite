#!/usr/bin/env bash
# Package the portable QEMU zip for Windows x64 (unzip and run, no NSIS/admin).
# Shared by the local cross-compile build and GitHub Actions (MSYS2).
#
# Usage: package-qemu-portable.sh BUILD_DIR DLL_DIR SOURCE_DIR OUT_ZIP VERSION
#   BUILD_DIR   QEMU build directory (contains qemu-system-x86_64.exe, qemu-img.exe, pc-bios/)
#   DLL_DIR     directory with dependency DLLs (sysroot/mingw64/bin or /mingw64/bin)
#   SOURCE_DIR  QEMU source tree (for LICENSE/COPYING, pc-bios/keymaps)
#   OUT_ZIP     output zip file
#   VERSION     e.g. 11.2.0
set -euo pipefail

BUILD_DIR="$1"; DLL_DIR="$2"; SOURCE_DIR="$3"; OUT_ZIP="$4"; VERSION="$5"
OBJDUMP="${OBJDUMP:-x86_64-w64-mingw32-objdump}"
command -v "$OBJDUMP" >/dev/null || OBJDUMP=objdump

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/share/qemu"

for exe in qemu-system-x86_64.exe qemu-img.exe; do
  cp "$BUILD_DIR/$exe" "$STAGE/"
done

# Resolve dependency DLLs recursively: only copy DLLs present in DLL_DIR;
# Windows system DLLs (KERNEL32, WS2_32...) are not there, so they are skipped.
declare -A SEEN=()
queue=(qemu-system-x86_64.exe qemu-img.exe)
while [ "${#queue[@]}" -gt 0 ]; do
  cur="${queue[0]}"; queue=("${queue[@]:1}")
  [ -n "${SEEN[$cur]:-}" ] && continue
  SEEN[$cur]=1
  path="$STAGE/$cur"; [ -f "$path" ] || path="$DLL_DIR/$cur"
  [ -f "$path" ] || continue
  while read -r dll; do
    if [ -f "$DLL_DIR/$dll" ] && [ ! -f "$STAGE/$dll" ]; then
      cp "$DLL_DIR/$dll" "$STAGE/"
      queue+=("$dll")
    fi
  done < <("$OBJDUMP" -p "$path" | sed -n 's/.*DLL Name: //p' | tr -d '\r')
done

# Minimal firmware/keymaps for the q35 machine + vga std + virtio
for f in bios-256k.bin vgabios-stdvga.bin efi-virtio.rom kvmvapic.bin \
         linuxboot_dma.bin multiboot.bin vgabios-virtio.bin \
         edk2-x86_64-code.fd edk2-i386-vars.fd; do
  for d in "$BUILD_DIR/pc-bios" "$SOURCE_DIR/pc-bios"; do
    [ -f "$d/$f" ] && cp "$d/$f" "$STAGE/share/qemu/" && break
  done
done
[ -d "$SOURCE_DIR/pc-bios/keymaps" ] && cp -r "$SOURCE_DIR/pc-bios/keymaps" "$STAGE/share/qemu/"

# License + build info (QEMU is GPLv2: the license and a corresponding-source offer must ship with it)
for f in LICENSE COPYING COPYING.LIB; do
  [ -f "$SOURCE_DIR/$f" ] && cp "$SOURCE_DIR/$f" "$STAGE/"
done
cat > "$STAGE/BUILD-INFO.txt" <<EOF
QEMU $VERSION portable build for Android Simulator Lite (Windows x64)
Source: https://download.qemu.org/qemu-$VERSION.tar.xz
Configure: x86_64-softmmu, WHPX + TCG, SDL display, libslirp user net,
  dsound audio, zstd; no GTK/VNC/SPICE/Rust/docs/guest-agent.
License: QEMU is GPLv2 (see LICENSE/COPYING in this zip). The exact
  corresponding source is the unmodified upstream tarball above;
  build scripts are in the Android Simulator Lite repo (build/).
Bundled DLLs come from MSYS2 MINGW64 packages (glib, pixman, SDL2,
  libslirp, pcre2, libffi, gettext, libiconv, zlib, zstd, libpng,
  libjpeg-turbo, gcc runtime) under their respective licenses.
EOF

mkdir -p "$(dirname "$OUT_ZIP")"
rm -f "$OUT_ZIP"
(cd "$STAGE" && zip -qr "$OUT_ZIP" .)
echo "Packaged: $OUT_ZIP"
unzip -l "$OUT_ZIP"
sha256sum "$OUT_ZIP" 2>/dev/null || shasum -a 256 "$OUT_ZIP"
