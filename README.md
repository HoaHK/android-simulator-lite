# Android Simulator Lite

A Genymotion / Android Device Manager-style Android VM that is **lightweight and installs with one command from git**: clone the repo, run the install script, and the script handles the rest — environment, virtualization, and the VM itself.

Default: **Android 12 (API 31), plain AOSP (`default`) — no Google Services, no Play Store**, 1.5GB RAM, 2 cores, 720×1280 display, host GPU. No Android Studio required.

## Install (first time)

Windows x64 — **one single script file, `simulator.ps1`** (install + control, config embedded). Clone and run:

```powershell
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite; cd android-simulator-lite; powershell -ep bypass -f simulator.ps1
```

That installs everything and opens the VM. Afterwards:

```powershell
powershell -ep bypass -f simulator.ps1 start     # reopen the VM
powershell -ep bypass -f simulator.ps1 stop      # stop it
powershell -ep bypass -f simulator.ps1 doctor    # check status/acceleration
powershell -ep bypass -f simulator.ps1 install-apk <file.apk>
```

(Or double-click `Install.bat` / `Start.bat` / `Stop.bat`.)

macOS/Linux:

```bash
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite && cd android-simulator-lite && chmod +x install.sh sim.sh && ./install.sh --yes
```

Already cloned? Run `powershell -ep bypass -f simulator.ps1` (Windows) or `./install.sh --yes` (macOS/Linux) in the repo folder. The older split scripts (`install.ps1` + `sim.ps1` + `config.env`) still work and share the same `.runtime/`.

> The own-VM QEMU route (`install-own.*`, further down) is experimental and not the default: upstream QEMU WHPX on Windows currently wedges the guest during early kernel boot on some machines.

## Stable route — Google Emulator (recommended)

### Install

### Windows (x64)

```powershell
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite
cd android-simulator-lite
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

To have the script enable Windows Hypervisor Platform (WHPX) too, open PowerShell **as Administrator**:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Yes -EnableVirtualization
```

After enabling WHPX you must **restart the machine** once, then rerun `install.ps1` (it is safe to rerun; finished parts are skipped).

### macOS / Linux

```bash
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite
cd android-simulator-lite
chmod +x install.sh sim.sh
./install.sh
```

## What the script does

1. **Checks virtualization**: WHPX (Windows), Hypervisor.Framework (macOS), KVM (Linux). On Windows it can enable WHPX when run as admin with `-EnableVirtualization`. VT-x/AMD-V in BIOS/UEFI cannot be enabled by a script — turn it on manually if it is off.
2. **Java**: uses Java 17+ if already installed; otherwise downloads a portable JRE 17 (Eclipse Temurin) into `.runtime/jre`, without touching the system.
3. **Official Android cmdline-tools** from Google (build pinned in `config.env`; the Windows build is SHA-256-verified).
4. Asks you to accept the **Android SDK License** (or pass `-Yes` / `--yes`), then `sdkmanager` installs exactly 3 packages: `platform-tools` (adb), `emulator`, and the system image `system-images;android-31;default;<abi>` — the ABI is picked from your CPU (`x86_64` for Intel/AMD, `arm64-v8a` for Apple Silicon).
5. **Creates the VM** `Lite_Android_12` with the lightweight config from `config.env`: 1536MB RAM, 256MB heap, 2 cores, 6GB data, 720×1280@320dpi, host GPU, camera/mic/sensors/GPS off, fastboot snapshot.
6. Runs `emulator -accel-check` to confirm virtualization acceleration, then starts the VM and waits for boot.

Everything downloaded lands in **`.runtime/`** next to the script (already in `.gitignore`): it does not touch any SDK/Java already on your machine, and deleting `.runtime` removes it all. The git repo only contains scripts + config — **the SDK/system image are not bundled in git** because of their size and Google's licensing; the script downloads them directly from Google/Adoptium at install time.

Expect roughly **1.2–1.8GB** of downloads the first time, and keep **≥10GB** of disk free. Later starts open the VM in a few seconds thanks to the snapshot.

## Usage

| Task | Windows | macOS / Linux |
|---|---|---|
| Start the VM | `.\sim.ps1 start` | `./sim.sh start` |
| Start headless (no window) | `.\sim.ps1 start --headless` | `./sim.sh start --headless` |
| Stop the VM | `.\sim.ps1 stop` | `./sim.sh stop` |
| Status / checks | `.\sim.ps1 status` / `doctor` | `./sim.sh status` / `doctor` |
| Install an APK | `.\sim.ps1 install-apk app.apk` | `./sim.sh install-apk app.apk` |
| Wipe VM data | `.\sim.ps1 wipe` | `./sim.sh wipe` |
| View logcat | `.\sim.ps1 logcat` | `./sim.sh logcat` |
| Remove the whole runtime | `.\sim.ps1 uninstall-runtime` | `./sim.sh uninstall-runtime` |

On Windows, if PowerShell blocks scripts, prefix with `powershell -ExecutionPolicy Bypass -File` as in the install command.

To change the config (RAM/cores/display/API level), edit `config.env` and rerun install — the existing VM keeps its data and only the new config is applied. To rebuild from scratch: `install.ps1 -Recreate` / `./install.sh --recreate`.

Preview the install plan without downloading or writing anything: `install.ps1 -DryRun` / `./install.sh --dry-run`.

## Known limits

- **No Google Services**: apps that need the Play Store, Google Maps, Firebase Cloud Messaging/push, or Google sign-in will not work fully. In return the VM is light and boots fast. If you need Google APIs, change `IMAGE_TAG=default` to `google_apis` in `config.env` and reinstall (heavier).
- **ARM-only APKs** (pure `armeabi-v7a`/`arm64-v8a` native libraries) may not install on the `x86_64` image (Intel/AMD Windows/Linux), because plain AOSP has no ARM translation like Genymotion. Prefer universal/x86_64 APKs. On Apple Silicon Macs the image is `arm64-v8a`, so this is not an issue.
- Windows ARM is not supported by Android Emulator yet; the script says so clearly and stops.
- Virtualization must be enabled in BIOS/UEFI (VT-x or AMD-V/SVM); without it the VM is very slow or will not run.

## Roadmap

- [ ] Own VM with no dependence on Google infrastructure (embedded QEMU + self-built image + own manager, Genymotion-style): see [docs/OWN-VM.md](docs/OWN-VM.md) — architecture, shortcuts considered (Cuttlefish/Waydroid/Bliss OS), and the P1 QEMU proof → P2 self-built image → P3 full manager roadmap.
- [ ] GUI manager (VM list, start/stop/clone/snapshot, APK drag-and-drop) — reusing the existing Rust AVD Manager, shipped via GitHub Releases instead of committing binaries to git.
- [ ] Multiple VMs / cloned instances, fake GPS/battery/camera.
- [ ] An `.exe` installer (NSIS) wrapping the script for users who are not comfortable with a CLI.
- [ ] GitHub Actions building and testing the scripts on Windows/macOS/Linux.

## License

Scripts in this repo: license not decided yet (TODO before publishing). The Android SDK, emulator, and system image are under Google's licenses — you accept them when the script asks during install. The Temurin JRE is GPLv2+CE from Eclipse Adoptium.

## Own VM, level 2 (Genymotion-style) — experimental preview

The main direction since 2026-12-30: **embedded QEMU + a self-distributed Android image + our own manager (`engine/simctl.py`)**, with no Android Studio/SDK/sdkmanager and nothing downloaded from Google. Architecture and roadmap: [docs/OWN-VM.md](docs/OWN-VM.md). Download sources are declared in `manifest.json`. P2a: QEMU 11.2.0 self-built from official source and packaged as a portable zip (`build/build-qemu-windows.sh`; CI in `.github/workflows/build-qemu-windows.yml` builds and uploads to GitHub Releases on `qemu-v*` tags). The installer prefers the portable package once the manifest has a project-channel URL; until it is hosted it falls back to the community NSIS build, or you can place `qemu-portable-win-x64-11.2.0.zip` in `.runtime-own/downloads/` to use it right away. The image is still Bliss OS 15 FOSS / Android 12L without GApps (P2b self-builds the image later).

End users just point at git and run one install command:

```powershell
# Windows x64 — clone and install in one go
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite; cd android-simulator-lite; powershell -ExecutionPolicy Bypass -File .\install-own.ps1
```

```bash
# macOS/Linux (system QEMU required: brew install qemu / apt install qemu-system-x86 qemu-utils)
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite && cd android-simulator-lite && ./install-own.sh
```

Git only holds the scripts/manager/manifest (a few dozen KB). The self-built portable QEMU and the Android image do not live in git: the install script downloads them using the URLs + SHA-256 declared in `manifest.json` (QEMU hosted on the project's GitHub Releases; see [docs/PUBLISH.md](docs/PUBLISH.md)).

The script: checks and auto-enables WHPX (requesting UAC if needed, asking before the restart), downloads embeddable Python if the machine has none, downloads + SHA-256-verifies + extracts the portable QEMU into `.runtime-own/qemu`, downloads the image, creates the `Lite_Android_12` VM (1GB RAM, 2 cores, 12GB qcow2 disk, WHPX/HVF/KVM acceleration), and boots from the ISO the first time to install Android onto the disk. After installing inside the QEMU window, shut the VM down and run `python engine/simctl.py start Lite_Android_12 --mark-installed` to boot straight from disk from then on.

Manage it with `simctl`: `list | start | stop | status | doctor | snapshot create/list/restore | clone | delete | install-apk`. Clones use qcow2 overlays, so they cost almost no disk; P1 snapshots only work while the VM is stopped.

Uninstall: everything lives in `.runtime-own/` next to the repo (VMs, image, QEMU, Python) — nothing is installed system-wide. One command removes it all:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-own.ps1 -Uninstall
# add -DisableVirtualization to also turn WHPX back off
```

```bash
./install-own.sh --uninstall
```

P1 limits, stated plainly: `vga std` graphics with software rendering (no virgl/ANGLE yet, so not as smooth as Genymotion), the image is an archived Bliss OS build with microG/F-Droid (P2 self-builds a vanilla one), Apple Silicon Macs must run slow TCG until an arm64 image exists, and it has **not yet been install/boot-tested on real Windows** — only unit tests, dry-runs, and a VM lifecycle test with a fake QEMU in a sandbox (the sandbox has no KVM).

