# Building our own VM, independent of Google — architecture and roadmap

The question: can we build our own virtual machine without depending on Google?

Short answer: **yes, at the level Genymotion operates at** — package our own hypervisor, build our own system image, write our own manager. Genymotion Desktop uses embedded QEMU as its default hypervisor and distributes its own Android images; it does not write a hypervisor from scratch. That is also the feasible level of independence for this project.

## Three levels of "not depending on Google"

| Level | What it means | Feasibility |
|---|---|---|
| 1. No Google Services | Plain AOSP image, no Play Store/GMS | Already done in the current build |
| 2. No dependence on Google infrastructure | No Android Studio/SDK/sdkmanager, no image downloads from Google, no Google license prompt at install; image + QEMU built/hosted by us, updates on our own channel | **The proposed target** — doable, see the roadmap below |
| 3. No Google-originated code | Rewrite Android/the hypervisor from scratch | Not realistic: Android is AOSP, led by Google; rewriting it is years of work for a whole team (BlueStacks/Genymotion took years). Even forks like LineageOS/Bliss OS are based on AOSP |

Note that level 2 still uses open-source code originating from AOSP/Linux/QEMU/Mesa — independence in **operation and distribution**, not in code origin. The Apache-2.0/GPL licenses of those components still apply (ship NOTICE files and source for GPL parts such as QEMU/the kernel).

## Target architecture (level 2)

```
Git repo (scripts + manager)
  └─ install: downloads from our own channel (GitHub Releases / object storage)
       ├─ Portable QEMU (prebuilt for Win/Mac/Linux, with virglrenderer/SwiftShader)
       ├─ Self-built Android image (x86_64 for Intel/AMD Win/Linux, arm64 for Apple Silicon)
       └─ Portable adb (built from AOSP platform-tools source, not via sdkmanager)
  └─ Manager (our own GUI/CLI)
       ├─ Create/clone/delete VMs: a directory each + qcow2 overlay on the base image (fast snapshot/clone)
       ├─ Run QEMU: -accel whpx (Windows) / hvf (macOS) / kvm (Linux)
       ├─ Control via QMP (QEMU Machine Protocol) + adb over TCP
       └─ Fake GPS/battery/network via a small guest agent inside the image
```

The hardest parts, in order:

1. **GPU acceleration**: Android needs gralloc/hwcomposer HALs that match virtio-gpu. The open path: minigbm + drm_hwcomposer + Mesa (virgl/ANGLE). virglrenderer is weaker on Windows than on Linux; the fallback is SwiftShader (software rendering — slow but works). This is where Google Emulator (gfxstream) and Genymotion invest the most.
2. **Self-built image**: fork `android-generic`/Bliss OS (which already has HALs for PCs/VMs) or take AOSP `aosp_x86_64` and add the virtio HALs ourselves. Building AOSP needs a strong Linux machine: official guidance recommends ~400GB of disk (250GB source + 150GB build) and at least 64GB RAM — that means a dedicated build server/self-hosted runner; it cannot build on user machines or in the current sandbox (4 cores/8GB RAM/119GB free).
3. **ARM translation**: APKs with only ARM native libraries on an x86_64 image need libndk/libhoudini — redistribution licensing is the blocker there; Genymotion cannot bundle it either. Accept the limit, or let users install it themselves.
4. **Emulated devices**: camera/mic/GPS/sensors/clipboard/shared folders — added gradually via virtio + the guest agent.
5. **Image maintenance**: security patches, signing the image with our own key, an update channel. Android 12 is past its official patch lifecycle, so a self-built image carries its own security responsibility.

## Shortcuts considered

- **Cuttlefish** (AOSP): AOSP's reference VM on crosvm/QEMU, but the host is Linux + KVM only and the UI is WebRTC — fits Linux CI/servers, not a Genymotion-style Windows/Mac desktop.
- **Waydroid**: an Android container (LineageOS) on Linux + Wayland, very light/fast, vanilla image without Google — but Linux-only, not a VM, does not run on Windows/Mac.
- **Bliss OS / Android-x86 ISO in QEMU/VirtualBox**: boots Android 12L in a VM right away, but GPU/audio/network drivers in a VM are shaky, and Bliss OS has paused public ISO releases (checked 12/2026) — fine as a proof step (P1), not something to depend on long-term.
- **Writing our own hypervisor**: rejected. QEMU is the shared open-source hypervisor behind both Google Emulator and Genymotion; rewriting it creates no matching value.

## Proposed roadmap

- **P0 — fallback**: a wrapper around Google Emulator (`install.ps1`/`install.sh`), one-command install. Fast and stable, but still depends on Google's SDK/image.
- **P1 — own-QEMU proof (preview built 2026-12-30)**: `install-own.ps1`/`install-own.sh` + `engine/simctl.py` + `manifest.json`. Windows: downloads embeddable Python if missing, QEMU 11.2.0 (SHA-256 verified, silent-installed into `.runtime-own/qemu`), and the Bliss OS 15.9.2 FOSS/Android 12L image; creates a qcow2 VM with 3GB RAM/2 cores/12GB disk, WHPX/HVF/KVM acceleration, first boot from the ISO to install Android onto the disk; `simctl` manages start/stop (QMP)/snapshot/clone overlay/install-apk. Graphics are `vga std` + software GLES (the configuration the community has proven boots BlissOS in QEMU). Unit tests, dry-runs, and a lifecycle test with a fake QEMU pass; **not yet boot-tested on real Windows** (the sandbox has no KVM) — boot time, smoothness, mouse/keyboard, networking, adb, and snapshots still need measuring on real hardware. P1 download sources are still community ones; `manifest.json` is the swap point to our own channel in P2.
- **P2a — self-built portable QEMU (first build done 2026-12-30, awaiting hosting + a real Windows test)**: cross-compiled successfully in the Linux sandbox into `qemu-portable-win-x64-11.2.0.zip`, 13,054,633 bytes, SHA-256 `57427840275cf9c22c8053e13281c28a7407d8831cfe7d4b805896c8a91eaf8e` (vs ~190MB for the community NSIS); PE/DLL inspection shows only Windows system DLLs outside the package, and WHPX is present in the binary. Caveat: the local build needed newer mingw-w64 headers than Ubuntu's for `whpx-all.c` (the VMX enum), and one QEMU unit test (`test-io-channel-file`, `stat64`) fails from the header mismatch — the two main executables build/link cleanly, and the MSYS2 CI will not hit that mismatch. Minimal config for simctl: `x86_64-softmmu` only, WHPX + TCG, SDL display, libslirp user net (adb hostfwd), dsound, zstd; GTK/VNC/SPICE/Rust/docs/guest-agent/tests removed. The package contains the exes + recursively resolved dependency DLLs + `share/qemu` firmware/keymaps + LICENSE/BUILD-INFO; unzip and run, no NSIS/admin. Reproducible scripts: `build/build-qemu-windows.sh` (MSYS2 MINGW64) + `build/package-qemu-portable.sh`; CI `.github/workflows/build-qemu-windows.yml` builds on windows-latest and uploads the asset to GitHub Releases on `qemu-v*` tags. The installer already prefers the portable package when `manifest.json` (`qemu.windows.portable.url`) has a real URL and falls back to the community NSIS until then; a zip placed in `.runtime-own/downloads/` is used right away too. GPL obligations: QEMU is GPLv2 — the zip ships LICENSE/COPYING and a BUILD-INFO pointing at the exact corresponding upstream source plus the build scripts in this repo; MSYS2 DLLs are under their own libraries' licenses. Still pending: choosing the GitHub repo name/publishing so the asset can be hosted and its URL + SHA-256 filled into the manifest, and a real Windows boot test.
  - Sandbox cross-compile: MinGW-w64 GCC 13 posix + an MSYS2 MINGW64 library sysroot (glib2/pixman/SDL2/libslirp/zstd…) extracted from official packages, meson/ninja, flex/bison. This proves the source + config build; release builds should use the MSYS2 CI above for a clean, reproducible result.
- **P2b — self-built image** (detailed plan: [P2B-PLAN.md](P2B-PLAN.md)): set up a Linux build server, fork android-generic/Bliss or AOSP 12, strip unneeded apps for lightness, sign with our own key, host the image + adb on GitHub Releases/object storage. Estimate: weeks to months depending on the GPU smoothness required. A separate arm64 build is needed for Apple Silicon Macs.
  - **Size target** (owner, 2026-12-30: the 2GB community ISO is too much): the P1 Bliss FOSS ISO is 2,019,557,376 bytes; even the older Go variant is 1.88GB, so swapping community variants barely helps. Real minimization is ours: vanilla variant (no FOSS app bundle/microG), only virtio/bochs GPU drivers instead of the full Mesa/firmware set for physical PCs, trimmed fonts/wallpapers/languages, shipped as a preinstalled compressed qcow2 (`.qcow2.zst`) instead of an installer ISO — target **under 1GB download**, ideally 700MB–1GB. An intermediate option before a full source build is repacking the community ISO with the same strips (est. 1.2–1.5GB) hosted on our own channel.
- **P3 — full manager**: GUI with VM list/clone/snapshot, APK drag-and-drop, fake GPS/battery/network, `.exe`/`.dmg` installers.

## Decisions to settle before P1

1. Target platform first: Windows x64 (easiest, WHPX) or also Apple Silicon Macs (adds an arm64 image)?
2. Main purpose: app testing/automation (prioritize adb/snapshot/headless) or a daily-driver virtual phone (prioritize GPU/audio/camera)?
3. Accept a community image in P1 as the proof, then self-build in P2?
