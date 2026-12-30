#!/usr/bin/env python3
"""simctl - own-VM engine (level 2, Genymotion-style).

Embedded QEMU + Android image from the project channel (manifest.json)
+ a manager written for this project. No Android Studio/SDK/sdkmanager,
nothing downloaded from Google. Python 3.9+ standard library only.

Commands: doctor | install | create | list | start | stop | status |
          snapshot | clone | delete | install-apk
"""
import argparse
import hashlib
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RUNTIME = Path(os.environ.get("SIM_OWN_RUNTIME", ROOT / ".runtime-own"))
MANIFEST = ROOT / "manifest.json"


def load_manifest():
    with open(MANIFEST, encoding="utf-8") as f:
        return json.load(f)


def is_windows():
    return sys.platform.startswith("win")


def exe(name):
    return name + ".exe" if is_windows() else name


def find_qemu():
    """Find qemu-system-x86_64: own runtime first, then PATH, then Program Files."""
    candidates = [
        RUNTIME / "qemu" / exe("qemu-system-x86_64"),
        RUNTIME / "qemu" / "bin" / exe("qemu-system-x86_64"),
    ]
    for c in candidates:
        if c.exists():
            return c
    found = shutil.which(exe("qemu-system-x86_64")) or shutil.which("qemu-system-x86_64")
    if found:
        return Path(found)
    if is_windows():
        for base in (os.environ.get("ProgramFiles", r"C:\Program Files"),
                     os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")):
            c = Path(base) / "qemu" / "qemu-system-x86_64.exe"
            if c.exists():
                return c
    return None


def find_qemu_img(qemu=None):
    if qemu is not None:
        c = qemu.parent / exe("qemu-img")
        if c.exists():
            return c
    found = shutil.which(exe("qemu-img")) or shutil.which("qemu-img")
    return Path(found) if found else None


def find_adb():
    c = RUNTIME / "platform-tools" / exe("adb")
    if c.exists():
        return c
    found = shutil.which(exe("adb")) or shutil.which("adb")
    return Path(found) if found else None


def default_accel(system=None, machine=None, kvm_exists=None):
    """Accelerator for the host OS. The P1 guest is x86_64."""
    system = system or platform.system()
    machine = machine or platform.machine()
    if system == "Windows":
        return "whpx"
    if system == "Darwin":
        # Apple Silicon cannot run an x86_64 guest under HVF -> TCG (slow) until an arm64 image exists
        return "hvf" if machine in ("x86_64", "AMD64") else "tcg"
    if system == "Linux":
        if kvm_exists is None:
            kvm_exists = Path("/dev/kvm").exists() and os.access("/dev/kvm", os.W_OK)
        return "kvm" if kvm_exists else "tcg"
    return "tcg"


def vm_dir(name):
    return RUNTIME / "vms" / name


def load_vm(name):
    p = vm_dir(name) / "vm.json"
    if not p.exists():
        raise SystemExit(f"No VM named '{name}' yet. Create it with: simctl create {name}")
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def save_vm(vm):
    d = vm_dir(vm["name"])
    d.mkdir(parents=True, exist_ok=True)
    with open(d / "vm.json", "w", encoding="utf-8") as f:
        json.dump(vm, f, indent=2)


def image_path(manifest):
    """Path of the downloaded image file (ISO, .qcow2.zst, or plain .qcow2)."""
    return RUNTIME / "images" / manifest["image"]["file"]


def image_kind(manifest):
    """'iso' (installer ISO, P1) or 'qcow2' (preinstalled disk, P2b)."""
    return manifest["image"].get("kind", "iso")


def base_image_path(manifest):
    """Decompressed base disk for kind=qcow2 (VM disks are overlays on it)."""
    name = manifest["image"]["file"]
    if name.endswith(".zst"):
        name = name[:-len(".zst")]
    return RUNTIME / "images" / name


def build_overlay_create_args(qemu_img, base, disk):
    """qemu-img command creating a VM disk as an overlay on the base image.

    No size argument: the overlay inherits the base image's virtual size.
    Pure function, unit-tested.
    """
    return [str(qemu_img), "create", "-f", "qcow2",
            "-b", str(base), "-F", "qcow2", str(disk)]


def _stdlib_zstd():
    """compression.zstd module (Python 3.14+), or None."""
    try:
        from compression import zstd
        return zstd
    except ImportError:
        return None


def find_zstd():
    """Bundled zstd binary in the runtime first, then PATH."""
    for c in (RUNTIME / exe("zstd"), RUNTIME / "zstd" / exe("zstd"),
              RUNTIME / "qemu" / exe("zstd")):
        if c.exists():
            return c
    found = shutil.which(exe("zstd")) or shutil.which("zstd")
    return Path(found) if found else None


def decompress_image(src, dest):
    """Turn a downloaded .qcow2.zst into the base .qcow2 (plain .qcow2 passes through)."""
    src, dest = Path(src), Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not src.name.endswith(".zst"):
        if src.resolve() != dest.resolve():
            shutil.copyfile(src, dest)
        return dest
    tmp = dest.with_name(dest.name + ".tmp")
    zstd = _stdlib_zstd()
    if zstd is not None:
        print(f"Decompressing {src.name} (stdlib compression.zstd)...")
        with zstd.ZstdFile(src, "rb") as fin, open(tmp, "wb") as fout:
            shutil.copyfileobj(fin, fout, 1024 * 1024)
    else:
        binary = find_zstd()
        if not binary:
            raise SystemExit(
                "Cannot decompress the .qcow2.zst image: no zstd available. "
                "Install zstd (https://github.com/facebook/zstd/releases), "
                "use Python 3.14+ (stdlib compression.zstd), or place a zstd "
                f"binary in {RUNTIME} - then rerun: simctl install")
        print(f"Decompressing {src.name} ({binary})...")
        result = subprocess.run([str(binary), "-d", "-f", str(src), "-o", str(tmp)])
        if result.returncode != 0:
            tmp.unlink(missing_ok=True)
            raise SystemExit(f"zstd decompression failed (exit {result.returncode}): {src}")
    tmp.replace(dest)
    return dest


def build_qemu_args(qemu, vm, iso=None, install=False, headless=False, accel=None):
    """Build the QEMU command for one VM. Pure function, unit-tested."""
    accel = accel or default_accel()
    # WHPX rejects -cpu host passthrough (guest wedges, "Failed to set
    # register" in qemu.log); qemu64 + SSE4/popcnt/aes is the proven safe
    # ceiling - AVX/XSAVE features also break upstream WHPX.
    if accel == "tcg":
        cpu = "max"
    elif accel == "whpx":
        cpu = "qemu64,+ssse3,+sse4.1,+sse4.2,+popcnt,+aes"
    else:
        cpu = "host"
    args = [
        str(qemu),
        "-machine", "q35",
        "-accel", accel,
        "-cpu", cpu,
        "-smp", str(vm["cores"]),
        "-m", str(vm["ram_mb"]),
        "-drive", f"file={vm['disk']},if=virtio,format=qcow2",
        "-netdev", f"user,id=net0,hostfwd=tcp::{vm['adb_host_port']}-:{vm['adb_guest_port']}",
        "-device", "virtio-net-pci,netdev=net0",
        "-usb", "-device", "usb-tablet",
        "-vga", vm.get("vga", "std"),
        "-qmp", f"tcp:127.0.0.1:{vm['qmp_port']},server,nowait",
        "-name", vm["name"],
    ]
    # The portable QEMU package (P2) keeps firmware/keymaps in share/qemu
    # next to the exe: pass -L explicitly instead of relying on the compiled-in datadir.
    share = Path(qemu).parent / "share" / "qemu"
    if share.is_dir():
        args += ["-L", str(share)]
    if install:
        if not iso:
            raise ValueError("install mode needs an ISO path")
        args += ["-cdrom", str(iso), "-boot", "order=d"]
    else:
        args += ["-boot", "order=c"]
    if headless:
        args += ["-display", "none"]
    return args


def pid_alive(pid):
    if not pid:
        return False
    if is_windows():
        out = subprocess.run(["tasklist", "/FI", f"PID eq {pid}"],
                             capture_output=True, text=True)
        return str(pid) in out.stdout
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def read_pid(vm):
    p = vm_dir(vm["name"]) / "qemu.pid"
    try:
        return int(p.read_text().strip())
    except (OSError, ValueError):
        return None


def qmp_command(port, command, timeout=5):
    """Send one QMP command, return the response dict."""
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as s:
        f = s.makefile("rw", encoding="utf-8", newline="\n")
        f.readline()  # greeting
        f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush()
        f.readline()
        f.write(json.dumps({"execute": command}) + "\n"); f.flush()
        return json.loads(f.readline() or "{}")


# Parallel download with resume: mirrors usually throttle each single
# connection, so one stream for 2GB is very slow. Split into 8MB chunks,
# 8 workers, rotate mirrors on failure, and save finished-chunk state
# next to the .part file so Ctrl+C + rerun resumes instead of restarting.
DL_CHUNK = 8 * 1024 * 1024
DL_WORKERS = 8


def _dl_probe(urls):
    """Return (usable_url, total_bytes) if the server supports Range, else (None, 0)."""
    for url in urls:
        try:
            req = urllib.request.Request(url, headers={
                "User-Agent": "android-simulator-lite", "Range": "bytes=0-0"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                cr = resp.headers.get("Content-Range") or ""
                if resp.status == 206 and "/" in cr:
                    return url, int(cr.rsplit("/", 1)[1])
        except Exception:
            continue
    return None, 0


def _progress(done, total, speed=0, eta=0):
    pct = done * 100 // total if total else 0
    bar = "#" * (pct // 5) + "-" * (20 - pct // 5)
    line = f"\r  [{bar}] {pct}%  {done / 1e6:.0f}/{total / 1e6:.0f} MB"
    if speed:
        line += f"  {speed / 1e6:.1f} MB/s, ~{eta / 60:.0f} min left"
    print(line + "   ", end="", flush=True)


def download(urls, dest, sha256=""):
    import queue
    import threading
    if isinstance(urls, str):
        urls = [urls]
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_suffix(dest.suffix + ".part")
    state_file = dest.with_suffix(dest.suffix + ".part.json")
    print(f"Downloading {dest.name}")
    probe_url, total = _dl_probe(urls)
    if not total:  # server has no Range support: single-stream download
        req = urllib.request.Request(urls[0], headers={"User-Agent": "android-simulator-lite"})
        done = 0
        with urllib.request.urlopen(req) as resp, open(part, "wb") as out:
            total = int(resp.headers.get("Content-Length") or 0)
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)
                done += len(chunk)
                if total:
                    _progress(done, total)
        print()
    else:
        n_chunks = (total + DL_CHUNK - 1) // DL_CHUNK
        done_chunks = set()
        if state_file.exists() and part.exists():
            try:
                st = json.loads(state_file.read_text(encoding="utf-8"))
                if st.get("total") == total:
                    done_chunks = set(st.get("done", []))
            except Exception:
                done_chunks = set()
        elif part.exists():
            # .part left by the old single-stream downloader: the file prefix is already downloaded
            prefix = part.stat().st_size
            done_chunks = {i for i in range(n_chunks) if (i + 1) * DL_CHUNK <= prefix}
            if done_chunks:
                print(f"  Resuming from existing partial download: {prefix / 1e6:.0f} MB")
        with open(part, "r+b" if part.exists() else "w+b") as f:
            f.truncate(total)
        todo = queue.Queue()
        for i in range(n_chunks):
            if i not in done_chunks:
                todo.put(i)
        lock = threading.Lock()
        done_bytes = [sum(min(DL_CHUNK, total - i * DL_CHUNK) for i in done_chunks)]
        session_bytes = [0]
        errors = []
        started = time.time()
        out = open(part, "r+b")

        def save_state():
            state_file.write_text(json.dumps(
                {"total": total, "done": sorted(done_chunks)}), encoding="utf-8")

        def worker(wid):
            while True:
                try:
                    i = todo.get_nowait()
                except queue.Empty:
                    return
                start, end = i * DL_CHUNK, min(total, (i + 1) * DL_CHUNK) - 1
                last_err = None
                for attempt in range(len(urls) * 3):
                    url = urls[(wid + attempt) % len(urls)]
                    try:
                        req = urllib.request.Request(url, headers={
                            "User-Agent": "android-simulator-lite",
                            "Range": f"bytes={start}-{end}"})
                        with urllib.request.urlopen(req, timeout=60) as resp:
                            if resp.status != 206:
                                raise IOError(f"HTTP {resp.status}")
                            data = resp.read()
                        if len(data) != end - start + 1:
                            raise IOError(f"short read: {len(data)}/{end - start + 1} bytes")
                        with lock:
                            out.seek(start)
                            out.write(data)
                            out.flush()
                            done_chunks.add(i)
                            done_bytes[0] += len(data)
                            session_bytes[0] += len(data)
                            save_state()
                            elapsed = max(time.time() - started, 0.1)
                            speed = session_bytes[0] / elapsed
                            eta = (total - done_bytes[0]) / speed if speed else 0
                            _progress(done_bytes[0], total, speed, eta)
                        last_err = None
                        break
                    except Exception as e:  # try another mirror
                        last_err = e
                if last_err is not None:
                    with lock:
                        errors.append(f"chunk {i}: {last_err}")
                todo.task_done()

        threads = [threading.Thread(target=worker, args=(w,), daemon=True)
                   for w in range(DL_WORKERS)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        out.close()
        print()
        if errors:
            raise SystemExit("Download failed (rerun to resume): " + "; ".join(errors[:3]))
        state_file.unlink(missing_ok=True)
    if sha256:
        h = hashlib.sha256()
        with open(part, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
        if h.hexdigest().lower() != sha256.lower():
            part.unlink(missing_ok=True)
            raise SystemExit(f"SHA-256 mismatch: {h.hexdigest()}")
        print("SHA-256 OK.")
    part.replace(dest)


# ---------------- commands ----------------

def cmd_doctor(args):
    m = load_manifest()
    qemu = find_qemu()
    print(f"Host: {platform.system()} {platform.machine()}, Python {platform.python_version()}")
    print(f"Runtime: {RUNTIME}")
    print(f"QEMU: {qemu or 'NOT INSTALLED - run install-own'}")
    if qemu:
        out = subprocess.run([str(qemu), "--version"], capture_output=True, text=True)
        print(" ", (out.stdout or out.stderr).strip().splitlines()[0])
    print(f"qemu-img: {find_qemu_img(qemu) or 'NOT INSTALLED'}")
    print(f"adb: {find_adb() or 'not found (needed for install-apk)'}")
    print(f"Default accelerator: {default_accel()}")
    iso = image_path(m)
    kind = image_kind(m)
    print(f"Image: {m['image']['id']} Android {m['image']['android']} (kind: {kind})")
    print(f"  file: {iso} ({'downloaded' if iso.exists() else 'NOT DOWNLOADED - run install-own'})")
    if kind == "qcow2":
        base = base_image_path(m)
        size = f"{base.stat().st_size / 1e6:.0f} MB" if base.exists() else "NOT PRESENT - run install-own"
        print(f"  base image: {base} ({size})")
    if default_accel() == "tcg":
        print("WARNING: falling back to TCG (no hardware virtualization) - the VM will be very slow.")
        print("  Windows: enable VT-x/AMD-V + WHPX. Linux: /dev/kvm required. Apple Silicon Mac: wait for the arm64 image (P2).")
    return 0


def cmd_install(args):
    m = load_manifest()
    iso = image_path(m)
    kind = image_kind(m)
    if args.dry_run:
        print(f"[DRY-RUN] Download image {m['image']['id']} from {m['image']['url']}")
        print(f"[DRY-RUN] -> {iso}")
        if kind == "qcow2":
            print(f"[DRY-RUN] Decompress to base image {base_image_path(m)}")
            print(f"[DRY-RUN] Create VM {m['profile']['name']}: RAM {m['profile']['ram_mb']}MB, "
                  f"{m['profile']['cores']} core, disk as qcow2 overlay on the base image")
        else:
            print(f"[DRY-RUN] Create VM {m['profile']['name']}: RAM {m['profile']['ram_mb']}MB, "
                  f"{m['profile']['cores']} core, disk {m['profile']['disk_gb']}GB qcow2")
        print("[DRY-RUN] Nothing will be downloaded or written.")
        return 0
    (RUNTIME / "images").mkdir(parents=True, exist_ok=True)
    (RUNTIME / ".android-simulator-lite-own-runtime").touch()
    if kind == "qcow2":
        base = base_image_path(m)
        if base.exists() and not args.force:
            print(f"Base image already present: {base}")
        else:
            if iso.exists() and not args.force:
                print(f"Image already downloaded: {iso}")
            else:
                download([m["image"]["url"]] + m["image"].get("mirrors", []), iso,
                         m["image"].get("sha256", ""))
            decompress_image(iso, base)
    elif iso.exists() and not args.force:
        print(f"Image already present: {iso}")
    else:
        download([m["image"]["url"]] + m["image"].get("mirrors", []), iso,
                 m["image"].get("sha256", ""))
    return cmd_create(argparse.Namespace(name=m["profile"]["name"], ram=None, cores=None,
                                         disk_gb=None, force=args.force))


def cmd_create(args):
    m = load_manifest()
    prof = m["profile"]
    name = args.name or prof["name"]
    d = vm_dir(name)
    if (d / "vm.json").exists() and not args.force:
        print(f"VM {name} already exists.")
        return 0
    qemu = find_qemu()
    qemu_img = find_qemu_img(qemu)
    if not qemu_img:
        raise SystemExit("qemu-img not found. Install QEMU first (install-own), then rerun.")
    d.mkdir(parents=True, exist_ok=True)
    disk = d / "disk.qcow2"
    disk_gb = args.disk_gb or prof["disk_gb"]
    kind = image_kind(m)
    base = base_image_path(m) if kind == "qcow2" else None
    if kind == "qcow2" and not base.exists():
        raise SystemExit(f"Base image {base} not present yet. Run: simctl install")
    if not disk.exists() or args.force:
        if kind == "qcow2":
            # Preinstalled image: VM disk is an overlay on the base, boots straight to Android
            subprocess.run(build_overlay_create_args(qemu_img, base, disk), check=True)
        else:
            subprocess.run([str(qemu_img), "create", "-f", "qcow2", str(disk), f"{disk_gb}G"],
                           check=True)
    # Per-name QMP/adb ports so several VMs can run at once
    seed = sum(name.encode()) % 400
    vm = {
        "name": name,
        "image": m["image"]["id"],
        "disk": str(disk),
        "ram_mb": args.ram or prof["ram_mb"],
        "cores": args.cores or prof["cores"],
        "disk_gb": disk_gb,
        "adb_host_port": prof["adb_host_port"] + seed,
        "adb_guest_port": prof["adb_guest_port"],
        "qmp_port": 16900 + seed,
        "vga": prof.get("vga", "std"),
        "installed": kind == "qcow2",
        "image_kind": kind,
    }
    if kind == "qcow2":
        vm["base_image"] = str(base)
    save_vm(vm)
    if kind == "qcow2":
        print(f"Created VM {name}: RAM {vm['ram_mb']}MB, {vm['cores']} cores, "
              "disk overlay on the preinstalled base image")
    else:
        print(f"Created VM {name}: RAM {vm['ram_mb']}MB, {vm['cores']} cores, disk {disk_gb}GB")
    if kind == "qcow2":
        print(f"Preinstalled image - start it directly: simctl start {name}")
    else:
        print(f"First boot (install Android onto the disk): simctl start {name} --install")
    return 0


def cmd_list(args):
    base = RUNTIME / "vms"
    if not base.exists():
        print("No VMs yet.")
        return 0
    for p in sorted(base.glob("*/vm.json")):
        vm = json.loads(p.read_text(encoding="utf-8"))
        state = "running" if pid_alive(read_pid(vm)) else "stopped"
        print(f"{vm['name']:<20} {state:<10} RAM {vm['ram_mb']}MB  adb localhost:{vm['adb_host_port']}")
    return 0


def cmd_start(args):
    m = load_manifest()
    vm = load_vm(args.name)
    if pid_alive(read_pid(vm)):
        print(f"{vm['name']} is already running.")
        return 0
    qemu = find_qemu()
    if not qemu:
        raise SystemExit("QEMU not found. Run install-own first.")
    # qcow2 VMs are preinstalled: --install/--mark-installed are harmless no-ops for them
    if vm.get("image_kind") == "qcow2" or (
            vm.get("image") == m["image"]["id"] and image_kind(m) == "qcow2"):
        install = False
    else:
        install = args.install or not vm.get("installed")
    iso = image_path(m)
    if install and not iso.exists():
        raise SystemExit(f"Image {iso} not downloaded yet. Run: simctl install")
    cmd = build_qemu_args(qemu, vm, iso=iso, install=install, headless=args.headless)
    if args.dry_run:
        print(" ".join(f'"{c}"' if " " in c else c for c in cmd))
        return 0
    def spawn(command):
        log = open(vm_dir(vm["name"]) / "qemu.log", "ab")
        kwargs = {"stdout": log, "stderr": log}
        if is_windows():
            kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP
        else:
            kwargs["start_new_session"] = True
        return subprocess.Popen(command, **kwargs)

    accel = default_accel()
    proc = spawn(cmd)
    # If hardware virtualization (WHPX/HVF/KVM) is off, QEMU exits right away:
    # retry with TCG so it still boots (slowly) instead of erroring out, with a clear warning.
    try:
        proc.wait(timeout=3)
        if accel != "tcg":
            print(f"WARNING: accelerator {accel} is unavailable (virtualization off?), "
                  "switching to TCG - the VM will be very slow.")
            print("  Enable VT-x/AMD-V + WHPX (Windows) and start again for full speed.")
            accel = "tcg"
            cmd = build_qemu_args(qemu, vm, iso=iso, install=install,
                                  headless=args.headless, accel="tcg")
            proc = spawn(cmd)
    except subprocess.TimeoutExpired:
        pass
    (vm_dir(vm["name"]) / "qemu.pid").write_text(str(proc.pid))
    print(f"Started {vm['name']} (PID {proc.pid}, accel {accel}).")
    if install:
        print("First boot: install Android onto the virtio disk in the QEMU window,")
        print("then shut the VM down and run: simctl start " + vm["name"] + " --mark-installed")
    print(f"adb (after enabling ADB over network in Android): adb connect localhost:{vm['adb_host_port']}")
    return 0


def cmd_stop(args):
    vm = load_vm(args.name)
    pid = read_pid(vm)
    if not pid_alive(pid):
        print(f"{vm['name']} is not running.")
        return 0
    try:
        qmp_command(vm["qmp_port"], "system_powerdown")
        print("Sent ACPI power-down, waiting up to 30s...")
        for _ in range(30):
            if not pid_alive(pid):
                print("Stopped.")
                return 0
            time.sleep(1)
    except OSError:
        pass
    print("Graceful shutdown failed, terminating the QEMU process.")
    if is_windows():
        subprocess.run(["taskkill", "/PID", str(pid), "/F"], capture_output=True)
    else:
        os.kill(pid, 15)
    return 0


def cmd_status(args):
    vm = load_vm(args.name)
    pid = read_pid(vm)
    print(f"{vm['name']}: {'running, PID ' + str(pid) if pid_alive(pid) else 'stopped'}")
    print(f"  disk: {vm['disk']}")
    print(f"  adb: localhost:{vm['adb_host_port']}  QMP: 127.0.0.1:{vm['qmp_port']}")
    print(f"  Android installed on disk: {bool(vm.get('installed'))}")
    return 0


def cmd_snapshot(args):
    vm = load_vm(args.name)
    qemu_img = find_qemu_img(find_qemu())
    if not qemu_img:
        raise SystemExit("qemu-img not found.")
    if args.action in ("create", "restore") and pid_alive(read_pid(vm)):
        raise SystemExit("Stop the VM before snapshot/restore (P1 snapshots only work while stopped).")
    flag = {"create": "-c", "list": "-l", "restore": "-a", "delete": "-d"}[args.action]
    cmd = [str(qemu_img), "snapshot", flag]
    if args.action != "list":
        if not args.snap:
            raise SystemExit("Snapshot name required.")
        cmd.append(args.snap)
    cmd.append(vm["disk"])
    return subprocess.run(cmd).returncode


def cmd_clone(args):
    src = load_vm(args.name)
    if pid_alive(read_pid(src)):
        raise SystemExit("Stop the source VM before cloning.")
    qemu_img = find_qemu_img(find_qemu())
    if not qemu_img:
        raise SystemExit("qemu-img not found.")
    d = vm_dir(args.new_name)
    if (d / "vm.json").exists():
        raise SystemExit(f"VM {args.new_name} already exists.")
    d.mkdir(parents=True, exist_ok=True)
    disk = d / "disk.qcow2"
    subprocess.run([str(qemu_img), "create", "-f", "qcow2", "-F", "qcow2",
                    "-b", src["disk"], str(disk)], check=True)
    vm = dict(src)
    seed = sum(args.new_name.encode()) % 400
    vm.update(name=args.new_name, disk=str(disk),
              adb_host_port=15555 + seed, qmp_port=16900 + seed)
    save_vm(vm)
    print(f"Cloned {args.name} -> {args.new_name} (qcow2 overlay, almost no extra disk).")
    return 0


def cmd_delete(args):
    vm = load_vm(args.name)
    if pid_alive(read_pid(vm)):
        raise SystemExit("Stop the VM before deleting it.")
    d = vm_dir(vm["name"]).resolve()
    if RUNTIME.resolve() not in d.parents:
        raise SystemExit(f"Refusing to delete outside the runtime directory: {d}")
    if not args.yes:
        ans = input(f"Delete VM {vm['name']} and its disk? [y/N] ")
        if ans.lower() not in ("y", "yes"):
            print("Cancelled.")
            return 0
    shutil.rmtree(d)
    print(f"Deleted {vm['name']}.")
    return 0


def cmd_install_apk(args):
    vm = load_vm(args.name)
    adb = find_adb()
    if not adb:
        raise SystemExit("adb not found in PATH. Install platform-tools or wait for the bundled P2 package.")
    target = f"localhost:{vm['adb_host_port']}"
    subprocess.run([str(adb), "connect", target], check=False)
    return subprocess.run([str(adb), "-s", target, "install", "-r", args.apk]).returncode


def main(argv=None):
    p = argparse.ArgumentParser(prog="simctl", description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("doctor").set_defaults(fn=cmd_doctor)

    sp = sub.add_parser("install"); sp.add_argument("--dry-run", action="store_true")
    sp.add_argument("--force", action="store_true"); sp.set_defaults(fn=cmd_install)

    sp = sub.add_parser("create"); sp.add_argument("name", nargs="?")
    sp.add_argument("--ram", type=int); sp.add_argument("--cores", type=int)
    sp.add_argument("--disk-gb", type=int); sp.add_argument("--force", action="store_true")
    sp.set_defaults(fn=cmd_create)

    sub.add_parser("list").set_defaults(fn=cmd_list)

    sp = sub.add_parser("start"); sp.add_argument("name")
    sp.add_argument("--install", action="store_true", help="boot from the ISO to install Android")
    sp.add_argument("--headless", action="store_true")
    sp.add_argument("--dry-run", action="store_true", help="only print the QEMU command")
    sp.add_argument("--mark-installed", action="store_true",
                    help="mark Android as installed, boot from disk")
    sp.set_defaults(fn=cmd_start)

    for name, fn in (("stop", cmd_stop), ("status", cmd_status)):
        sp = sub.add_parser(name); sp.add_argument("name"); sp.set_defaults(fn=fn)

    sp = sub.add_parser("snapshot"); sp.add_argument("name")
    sp.add_argument("action", choices=["create", "list", "restore", "delete"])
    sp.add_argument("snap", nargs="?"); sp.set_defaults(fn=cmd_snapshot)

    sp = sub.add_parser("clone"); sp.add_argument("name"); sp.add_argument("new_name")
    sp.set_defaults(fn=cmd_clone)

    sp = sub.add_parser("delete"); sp.add_argument("name")
    sp.add_argument("--yes", action="store_true"); sp.set_defaults(fn=cmd_delete)

    sp = sub.add_parser("install-apk"); sp.add_argument("name"); sp.add_argument("apk")
    sp.set_defaults(fn=cmd_install_apk)

    args = p.parse_args(argv)
    if getattr(args, "mark_installed", False):
        vm = load_vm(args.name)
        vm["installed"] = True
        save_vm(vm)
        args.install = False
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
