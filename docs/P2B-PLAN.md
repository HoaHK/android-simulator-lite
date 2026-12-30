# P2b plan — self-built minimal Android image

Goal: replace the 2.02GB community Bliss OS ISO with **our own Android 12
x86_64 image, under 1GB to download (target 700MB–1GB)**, hosted on our
own channel, booting straight from disk with **no manual ISO install**.
This is the Genymotion model: embedded QEMU (done in P2a) + own image +
own manager + own update channel.

Why the community ISO is 2GB: it is an OS for physical PCs — Mesa drivers
and firmware for many GPUs/Wi-Fi chips/Surface devices, plus the FOSS app
bundle and microG. A VM only needs virtio/bochs. Even the Bliss "Go"
variant is 1.88GB, so swapping community variants is not minimization.

## Size budget (download, compressed)

| Piece | Budget | Notes |
|---|---|---|
| Kernel + initrd | ~30–50MB | VM-only config: virtio blk/net/gpu/input, bochs-drm fallback |
| System (vanilla, stripped) | ~500–700MB | No FOSS bundle/microG/GApps, trimmed fonts/wallpapers/languages, only VM GPU drivers |
| Vendor/HAL | ~30–60MB | virtio HALs, minigbm, software GLES or virgl |
| Packaging | qcow2 + zstd | Preinstalled disk, sparse; no installer ISO |
| **Total download** | **700MB–1GB** | vs 2.02GB today |

VM profile shrinks with it: RAM 3GB → 2GB, disk 12GB → 8GB default.

## Phases

### Phase 0 — Boot proof gate (in progress, blocks everything)
Finish the current P1 install on real Windows (WHPX): Bliss installer
boots, Android installs to disk, desktop reachable, adb over the forwarded
port, snapshot/clone work. Record boot time and smoothness.
**Gate:** if std-VGA software rendering is unusable, GPU work (virgl/
ANGLE) jumps the queue before image size work — a small image that stutters
is worthless. Any blocker found here gets raised and fixed first.

### Phase 1 — Build infrastructure
AOSP-scale builds cannot run on user machines or in a small sandbox
(official guidance: ~400GB disk, ≥64GB RAM, 16+ cores preferred; Bliss
docs: 350GB, 16GB RAM minimum, Ubuntu LTS not 24.04).
Options, in order of preference:
1. Self-hosted GitHub Actions runner on a dedicated Linux box/VM —
   reuses the existing workflow pattern from the QEMU build.
2. A rented build server used only for image releases.
3. Cloud builder with large disk/RAM, spun up per release.
Deliverable: one command/CI job that syncs source and builds the image
reproducibly; build scripts live in `build/` like the QEMU ones.
**Prepared 2026-12-30 (skeleton, before any build server exists):**
`build/build-image.sh` (preflight + sync + vanilla build + size report,
`--dry-run`/`--preflight-only`), `build/package-image.sh` (preinstalled
qcow2.zst + SHA-256, `--dry-run`; disk-layout step deliberately fails
loudly until validated against the first real build),
`build/strip-config.md`, and draft CI `.github/workflows/build-image.yml`
(self-hosted runner labelled `android-image-builder`, `workflow_dispatch`
+ `image-v*` tags; not triggered).

Verified build facts (2026-12-30; sources: docs.blissos.org
"Build bliss os 15.x" and github.com/BlissRoms-x86/manifest arcadia-x86
README + default.xml, read directly):
- Manifest `https://github.com/BlissRoms-x86/manifest.git`, branch
  `arcadia-x86`; default.xml pins AOSP `android-12.1.0_r22` (12L).
- `repo init -u … -b arcadia-x86 --git-lfs`, then
  `repo sync -c --force-sync --no-tags --no-clone-bundle -j$(nproc --all) --optimized-fetch --prune`.
- `BLISS_BUILD_VARIANT=vanilla` is the upstream **default**; `foss` adds
  microG + extra apps via `vendor/foss/update.sh`, `gapps` MindTheGapps.
- `lunch bliss_x86_64-userdebug`; `make iso_img` (manifest README) /
  `make blissify iso_img` (docs page) — skeleton uses the latter.
- Host: Ubuntu LTS, 16 cores preferred, 16GB RAM (32GB in a VM), 350GB
  disk (~170GB repo). Docs say NOT 24.04 (libncurses5 gone); the manifest
  README instead documents libncurses6→5 symlinks on 24.04+ plus Rust via
  rustup (cargo-ndk, bindgen-cli 0.69.1, cbindgen). Prefer 22.04 LTS.
- Unverified until first build: exact Mesa/vendor paths for strips,
  vanilla output sizes, and whether `blissify` is required vs plain
  `iso_img` for a vanilla build.

### Phase 2 — Source base decision
- **Fork Bliss OS / android-generic (recommended):** PC/VM HALs, kernel
  and Mesa already work; build the `vanilla` variant instead of `foss`
  (`BLISS_BUILD_VARIANT=vanilla`), Android 12L branch to match P1.
- **Plain AOSP `aosp_x86_64`:** cleaner and smaller in principle, but we
  own every HAL (graphics, input, audio, sensors) — months of extra work.
**Decided by owner 2026-12-30: fork Bliss/android-generic, `vanilla` variant** — keep the proven VM HALs, strip the physical-PC parts to get under 1GB. Plain AOSP is revisited only after the product has users.

### Phase 3 — Strip to VM-only
- Variant: vanilla — no microG, no F-Droid bundle, no GApps.
- Kernel: virtio (blk/net/gpu/input/console), bochs-drm, USB tablet;
  drop physical-PC drivers (Wi-Fi, Surface, touchscreen, sensors).
- Mesa: only virgl + softpipe/llvmpipe (+ bochs path); drop Intel/AMD/
  NVIDIA physical GPU drivers and their firmware blobs.
- Apps: keep launcher, Settings, Files, browser-lite or none; drop
  wallpapers, extra fonts, unused languages, sample media.
- Android Go-style low-RAM config so the 2GB RAM profile stays smooth.
- Sign with the project's own key; userdebug first, user build later.
Measure after each strip; the size budget table is the contract.
Concrete strip list with tree locations and estimated savings:
`build/strip-config.md` (estimates only until the first build's size
report replaces them with measured numbers).

### Phase 4 — Packaging: preinstalled disk, no ISO step
- Build a bootable disk image offline (system + data partitions), export
  compressed `qcow2.zst` with SHA-256; first boot goes straight to the
  Android desktop — the manual Bliss installer step disappears.
- `simctl.py`: add `kind: "qcow2"` image support next to `kind: "iso"` —
  download (parallel/resume already done), decompress, use as the VM's
  base disk with qcow2 overlays per VM (clone/snapshot stay as-is).
- Keep the ISO path as fallback until the qcow2 path is proven on
  Windows WHPX, Intel Mac HVF, and Linux KVM.

### Phase 5 — Own channel hosting
- Host the image on GitHub Releases (asset limit 2GiB — fits the <1GB
  target) or object storage if bandwidth/cost demands it.
- Fill `manifest.json` image URL + SHA-256 + size; installer code does
  not change (same swap point already used for QEMU in P2a).
- Delta updates later: chunk-level reuse so image updates download only
  changed blocks, not the whole image.

### Phase 6 — Verification matrix (before calling it done)
- Clean Windows x64: one git-clone command → desktop, WHPX confirmed,
  download size/time recorded.
- Boot time, input latency, network, adb install-apk, snapshot/restore,
  clone, stop/start cycle.
- Intel Mac (HVF) and Linux (KVM) smoke tests.
- Apple Silicon stays TCG-slow until a separate arm64 image exists —
  explicitly out of P2b scope unless the owner reprioritizes.

### Phase 7 — Maintenance
- Android 12 is past its official patch lifecycle: we own security
  responsibility for the image; document that honestly in the README.
- Release cadence: rebuild on demand (kernel/HAL fixes), versioned tags
  like the QEMU `qemu-v*` flow, manifest updated per release.

## Timeline (estimates, after Phase 0 passes)
- Phase 1–2 (infra + first vanilla build): 1–2 weeks of part-time work,
  mostly waiting on sync/build cycles.
- Phase 3 (strip to budget): 1–3 weeks, iterative measure-and-cut.
- Phase 4–5 (packaging + hosting + simctl qcow2): a few days.
- Phase 6 (verification): a few days with real hardware access.
Biggest unknowns: GPU smoothness on Windows WHPX (virgl/ANGLE maturity)
and build-server availability/cost.

## Decisions needed from owner
1. Build machine: self-hosted runner, rented server, or cloud builder?
2. ~~Source base~~ — decided 2026-12-30: Bliss/android-generic fork, vanilla variant.
3. microG: drop entirely (smallest) or keep as an optional add-on?
4. Publish order stays: boot proof on the POS machine first, GitHub
   publish after (already decided 2026-12-30).
