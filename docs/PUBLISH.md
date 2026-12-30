# Publishing to git: users just point at git and install

Distribution model: **git holds the lightweight code, GitHub Releases holds the heavy files**.

| Component | Where it lives | Why |
|---|---|---|
| Install scripts, `engine/simctl.py`, `manifest.json`, docs, workflow | Git repo | Lightweight, changes often, users update with `git pull` |
| Self-built portable QEMU (~13MB zip) | The repo's GitHub Releases | Binaries do not belong in git; CI builds and uploads automatically |
| Android image (~1.8GB ISO) | SourceForge for now (Bliss OS FOSS); the P2b self-built image goes to Releases/object storage | Far too heavy for git; Release assets are capped at 2GiB per file |
| Downloaded runtime, VM data (`.runtime-own/`) | The user's machine, gitignored | Never commit |

## End users

```powershell
git clone https://github.com/HoaHK/android-simulator-lite.git android-simulator-lite; cd android-simulator-lite; powershell -ExecutionPolicy Bypass -File .\install-own.ps1
```

One command: clone, the script auto-enables WHPX (UAC + asks about the restart), downloads the portable QEMU from Releases per `manifest.json` (SHA-256 verified), downloads the image, creates and boots the VM.

## First-publish checklist (project owner)

1. Decide the GitHub repo name (e.g. `android-simulator-lite`) and the license for the project's own code (QEMU in the portable package is GPLv2 and already ships with LICENSE/BUILD-INFO and the corresponding build scripts).
2. Create an empty GitHub repo and push the current code to `main`.
3. Tag `qemu-v11.2.0` and push the tag: the `.github/workflows/build-qemu-windows.yml` workflow builds QEMU with MSYS2 on windows-latest, packages the portable zip + SHA-256, and uploads it to GitHub Releases.
4. Take the `qemu-portable-win-x64-11.2.0.zip` asset URL from the new release, fill it into `manifest.json` at `qemu.windows.portable.url`, update `sha256`/`size_bytes` to match the CI build (it may differ from the local build), commit + push.
5. Clean test: on a fresh Windows machine, run exactly the one clone + install command above and confirm the script downloads QEMU from the project's Releases (no more community NSIS fallback).

From then on: script/manager changes are normal commits; a new QEMU means tagging `qemu-v<version>` and updating the URL/hash in the manifest — users just `git pull` and rerun the install script.
