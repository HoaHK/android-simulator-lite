# Strip config — Bliss vanilla → VM-only image (<1GB download)

Owner decision 2026-12-30: fork Bliss OS / android-generic, `vanilla`
variant, strip physical-PC parts. Baseline: community FOSS ISO
2,019,557,376 bytes. Every saving below is an **estimate until measured**
on the first vanilla build — record real numbers here as strips land.
Rule: one strip at a time, boot-test after each; size budget in
docs/P2B-PLAN.md is the contract.

## Keep (the VM depends on these)
- virtio: blk, net, gpu, input, console (`kernel/x86/common` config,
  `device/generic/common`)
- bochs-drm + std VGA path (proven P1 boot config), minigbm, Mesa
  virgl + softpipe/llvmpipe
- USB tablet input, evdev, adb, init/initrd, squashfs/ext4 system

## Strip list

| # | Item | Where it lives in the tree | How | Est. saving* |
|---|---|---|---|---|
| 1 | FOSS app bundle + microG | `vendor/foss` (only fetched by `update.sh` for foss builds) | Build `BLISS_BUILD_VARIANT=vanilla` (upstream default); never run `vendor/foss/update.sh` | 200–400MB |
| 2 | GApps / MindTheGapps | `vendor/gapps` | vanilla variant; do not set `gapps` | n/a (not in baseline FOSS ISO as GApps, microG counted in #1) |
| 3 | Physical GPU drivers (Intel/AMD/NVIDIA) + firmware blobs | Mesa build config in `external/mesa3d` / `vendor/mesa` (verify exact path in tree), `vendor/firmware` / kernel firmware | Mesa gallium drivers = virgl,softpipe only; drop i915/amdgpu/nouveau firmware | 150–350MB |
| 4 | Wi-Fi / Bluetooth firmware + drivers | kernel config (`kernel/x86/common`), firmware dirs | VM uses virtio-net; disable cfg80211/mac80211 vendor drivers | 50–150MB |
| 5 | Surface / touchscreen / pen (iptsd) | `BOARD_IS_SURFACE_BUILD` path, kernel surface patches | Never enable surface build; drop iptsd + touch drivers | 10–50MB |
| 6 | Physical sensors, camera HALs for PC webcams, audio codecs for PC hardware | `device/generic/common`, `hardware/` HAL selections | Keep virtio/emulated paths only; fake GPS/battery comes from our guest agent later | 20–80MB |
| 7 | Extra fonts, wallpapers, sample media, unused languages | `frameworks/base/data/fonts`, `packages/wallpapers`, product locale config in `device/generic` / Bliss vendor config | Trim to a core font set + en + major locales; one wallpaper | 50–150MB |
| 8 | Preinstalled non-essential apps | Bliss vendor/product makefiles (`vendor/bliss` — verify path) | Keep launcher, Settings, Files; drop the rest | 50–200MB |
| 9 | Kernel modules for physical PCs (storage controllers, NICs, sound cards) | `kernel/x86/common` defconfig/fragment | VM-only config: virtio + bochs + USB tablet + basic x86 platform | 30–100MB |
| 10 | Installer/ISO overhead | `iso_img` output | Ship preinstalled qcow2.zst instead (build/package-image.sh) | packaging gain, measure |

\* Estimates from component classes, **not measured**. First vanilla
build must produce a per-partition size report (build-image.sh prints
one) before any number here is quoted as real.

## Also apply
- Android Go-style low-RAM properties so the 2GB RAM VM profile stays
  smooth (`BOARD_IS_GO_BUILD=true` exists upstream for the Go variant —
  evaluate vs hand-picked low-RAM props; Go variant ISO was still
  1.88GB, so Go alone is not the minimization).
- Sign with the project's own key; `userdebug` first, `user` later.
- No proprietary extras: skip Widevine (`USE_WIDEVINE`) and libhoudini
  (`ANDROID_USE_INTEL_HOUDINI`) — licensing + size; ARM-only APKs stay
  an accepted limit (docs/OWN-VM.md).

## Verify after each strip
Boot in QEMU (WHPX/KVM), desktop reachable, adb install-apk, network,
input, snapshot/clone — the Phase 6 matrix in docs/P2B-PLAN.md.
