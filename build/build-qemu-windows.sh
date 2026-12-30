#!/usr/bin/env bash
# Build portable QEMU for Windows x64 from official source.
# Runs inside MSYS2 MINGW64 (GitHub Actions windows-latest uses this file).
# Cross-compiling from Linux: see docs/OWN-VM.md, P2 section (MSYS2 sysroot + MinGW).
set -euo pipefail

QEMU_VERSION="${QEMU_VERSION:-11.2.0}"
QEMU_TARBALL_SHA256="${QEMU_TARBALL_SHA256:-baae6eac4a6dbeffaff194e23f0fe7f72514480071bb2d0f0e9b70c3b4aaded5}"
WORK="${WORK:-$PWD/qemu-build}"
OUT_ZIP="${OUT_ZIP:-$PWD/qemu-portable-win-x64-$QEMU_VERSION.zip}"
mkdir -p "$WORK" && cd "$WORK"

if [ ! -f "qemu-$QEMU_VERSION.tar.xz" ]; then
  curl -fLO "https://download.qemu.org/qemu-$QEMU_VERSION.tar.xz"
fi
echo "$QEMU_TARBALL_SHA256  qemu-$QEMU_VERSION.tar.xz" | sha256sum -c -
[ -d "qemu-$QEMU_VERSION" ] || tar -xf "qemu-$QEMU_VERSION.tar.xz"

mkdir -p build && cd build
"../qemu-$QEMU_VERSION/configure" \
  --target-list=x86_64-softmmu \
  --prefix=/mingw64 \
  --disable-rust --disable-docs --disable-tests --disable-guest-agent --disable-gtk \
  --enable-sdl --disable-sdl-image \
  --disable-vnc --disable-spice --disable-usb-redir --disable-libusb \
  --disable-capstone --enable-slirp --enable-whpx --disable-xen \
  --disable-curl --disable-libssh --disable-rbd --disable-libiscsi \
  --disable-libnfs --disable-vde --disable-netmap --disable-vhost-vdpa \
  --disable-png --disable-opengl --disable-virglrenderer \
  --disable-dbus-display --disable-tpm --disable-smartcard --disable-fdt \
  --disable-bzip2 --disable-lzo --disable-snappy --enable-zstd \
  --audio-drv-list=dsound \
  --disable-werror --disable-debug-info
ninja -j"$(nproc)"

cd "$WORK"
bash "$(dirname "$0")/package-qemu-portable.sh" \
  "$WORK/build" "${MINGW_PREFIX:-/mingw64}/bin" "$WORK/qemu-$QEMU_VERSION" \
  "$OUT_ZIP" "$QEMU_VERSION"
