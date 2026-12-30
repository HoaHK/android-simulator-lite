import sys
import unittest
import unittest.mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "engine"))
import simctl  # noqa: E402

VM = {
    "name": "Lite_Android_12", "disk": "/tmp/disk.qcow2", "ram_mb": 3072,
    "cores": 2, "adb_host_port": 15555, "adb_guest_port": 5555,
    "qmp_port": 16900, "vga": "std",
}


class TestAccel(unittest.TestCase):
    def test_windows_whpx(self):
        self.assertEqual(simctl.default_accel("Windows", "AMD64"), "whpx")

    def test_mac_intel_hvf_apple_silicon_tcg(self):
        self.assertEqual(simctl.default_accel("Darwin", "x86_64"), "hvf")
        self.assertEqual(simctl.default_accel("Darwin", "arm64"), "tcg")

    def test_linux_kvm(self):
        self.assertEqual(simctl.default_accel("Linux", "x86_64", True), "kvm")
        self.assertEqual(simctl.default_accel("Linux", "x86_64", False), "tcg")


class TestQemuArgs(unittest.TestCase):
    def test_boot_disk_whpx(self):
        args = simctl.build_qemu_args("qemu-system-x86_64", VM, accel="whpx")
        joined = " ".join(args)
        self.assertIn("-accel whpx", joined)
        self.assertIn("-cpu host", joined)
        self.assertIn("-boot order=c", joined)
        self.assertIn("hostfwd=tcp::15555-:5555", joined)
        self.assertIn("if=virtio,format=qcow2", joined)
        self.assertNotIn("-cdrom", args)

    def test_install_mode_boots_iso(self):
        args = simctl.build_qemu_args("qemu", VM, iso="/tmp/bliss.iso",
                                      install=True, accel="kvm")
        self.assertIn("-cdrom", args)
        self.assertIn("order=d", args)

    def test_tcg_uses_max_cpu_and_headless(self):
        args = simctl.build_qemu_args("qemu", VM, accel="tcg", headless=True)
        joined = " ".join(args)
        self.assertIn("-cpu max", joined)
        self.assertIn("-display none", joined)

    def test_install_without_iso_raises(self):
        with self.assertRaises(ValueError):
            simctl.build_qemu_args("qemu", VM, install=True, accel="kvm")


class TestManifest(unittest.TestCase):
    def test_manifest_is_google_free_channel(self):
        m = simctl.load_manifest()
        self.assertNotIn("google.com", m["image"]["url"])
        self.assertNotIn("dl.google.com", m["qemu"]["windows"]["url"])
        self.assertEqual(m["profile"]["name"], "Lite_Android_12")

    def test_manifest_portable_qemu_channel(self):
        # P2: self-built portable package; the url is only filled once really hosted,
        # and a url requires a sha256 so the installer can verify it.
        p = simctl.load_manifest()["qemu"]["windows"]["portable"]
        self.assertTrue(p["file"].endswith(".zip"))
        if p["url"]:
            self.assertEqual(len(p["sha256"]), 64)


class TestPortableShareDir(unittest.TestCase):
    def test_dash_L_when_share_qemu_beside_exe(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            share = Path(d) / "share" / "qemu"
            share.mkdir(parents=True)
            exe = Path(d) / "qemu-system-x86_64.exe"
            exe.touch()
            args = simctl.build_qemu_args(exe, VM, accel="whpx")
            self.assertIn("-L", args)
            self.assertIn(str(share), args)


QCOW2_MANIFEST = {
    "image": {"id": "bliss-vanilla-15", "android": "12L (API 32)", "kind": "qcow2",
              "file": "bliss-vanilla-15.qcow2.zst",
              "url": "https://example.com/bliss-vanilla-15.qcow2.zst", "sha256": "ab" * 32},
    "profile": {"name": "Lite_Android_12", "ram_mb": 2048, "cores": 2, "disk_gb": 8,
                "adb_host_port": 15555, "adb_guest_port": 5555, "vga": "std"},
}
ISO_MANIFEST = {
    "image": {"id": "blissos-15.9.2-foss-x86_64", "android": "12L (API 32)", "kind": "iso",
              "file": "Bliss.iso", "url": "https://example.com/Bliss.iso", "sha256": ""},
    "profile": dict(QCOW2_MANIFEST["profile"]),
}


class TestQcow2Image(unittest.TestCase):
    def test_overlay_create_args(self):
        args = simctl.build_overlay_create_args("qemu-img", "/img/base.qcow2", "/vm/disk.qcow2")
        self.assertEqual(args, ["qemu-img", "create", "-f", "qcow2",
                                "-b", "/img/base.qcow2", "-F", "qcow2", "/vm/disk.qcow2"])

    def test_base_image_path_strips_zst(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            with unittest.mock.patch.object(simctl, "RUNTIME", Path(d)):
                self.assertEqual(simctl.base_image_path(QCOW2_MANIFEST),
                                 Path(d) / "images" / "bliss-vanilla-15.qcow2")
                self.assertEqual(simctl.image_kind(QCOW2_MANIFEST), "qcow2")
                self.assertEqual(simctl.image_kind(ISO_MANIFEST), "iso")
                self.assertEqual(simctl.image_kind({"image": {}}), "iso")

    def test_qcow2_vm_boots_from_disk_no_cdrom(self):
        vm = dict(VM, image_kind="qcow2", installed=True)
        args = simctl.build_qemu_args("qemu", vm, install=False, accel="whpx")
        self.assertNotIn("-cdrom", args)
        self.assertIn("order=c", args)

    def test_create_qcow2_makes_overlay_and_marks_installed(self):
        import argparse, tempfile
        with tempfile.TemporaryDirectory() as d:
            runtime = Path(d)
            (runtime / "images").mkdir()
            (runtime / "images" / "bliss-vanilla-15.qcow2").touch()
            calls = []
            with unittest.mock.patch.object(simctl, "RUNTIME", runtime), \
                 unittest.mock.patch.object(simctl, "load_manifest", return_value=QCOW2_MANIFEST), \
                 unittest.mock.patch.object(simctl, "find_qemu", return_value=Path("qemu")), \
                 unittest.mock.patch.object(simctl, "find_qemu_img", return_value=Path("qemu-img")), \
                 unittest.mock.patch.object(simctl.subprocess, "run",
                                            side_effect=lambda cmd, **kw: calls.append(cmd)):
                rc = simctl.cmd_create(argparse.Namespace(
                    name=None, ram=None, cores=None, disk_gb=None, force=False))
            self.assertEqual(rc, 0)
            self.assertEqual(calls, [simctl.build_overlay_create_args(
                "qemu-img", runtime / "images" / "bliss-vanilla-15.qcow2",
                runtime / "vms" / "Lite_Android_12" / "disk.qcow2")])
            import json
            vm = json.loads((runtime / "vms" / "Lite_Android_12" / "vm.json").read_text())
            self.assertTrue(vm["installed"])
            self.assertEqual(vm["image_kind"], "qcow2")

    def test_create_iso_unchanged_empty_disk_not_installed(self):
        import argparse, tempfile
        with tempfile.TemporaryDirectory() as d:
            runtime = Path(d)
            calls = []
            with unittest.mock.patch.object(simctl, "RUNTIME", runtime), \
                 unittest.mock.patch.object(simctl, "load_manifest", return_value=ISO_MANIFEST), \
                 unittest.mock.patch.object(simctl, "find_qemu", return_value=Path("qemu")), \
                 unittest.mock.patch.object(simctl, "find_qemu_img", return_value=Path("qemu-img")), \
                 unittest.mock.patch.object(simctl.subprocess, "run",
                                            side_effect=lambda cmd, **kw: calls.append(cmd)):
                rc = simctl.cmd_create(argparse.Namespace(
                    name=None, ram=None, cores=None, disk_gb=None, force=False))
            self.assertEqual(rc, 0)
            self.assertEqual(calls, [["qemu-img", "create", "-f", "qcow2",
                                      str(runtime / "vms" / "Lite_Android_12" / "disk.qcow2"), "8G"]])
            import json
            vm = json.loads((runtime / "vms" / "Lite_Android_12" / "vm.json").read_text())
            self.assertFalse(vm["installed"])
            self.assertEqual(vm["image_kind"], "iso")

    def test_install_qcow2_downloads_and_decompresses(self):
        import argparse, tempfile
        with tempfile.TemporaryDirectory() as d:
            runtime = Path(d)
            with unittest.mock.patch.object(simctl, "RUNTIME", runtime), \
                 unittest.mock.patch.object(simctl, "load_manifest", return_value=QCOW2_MANIFEST), \
                 unittest.mock.patch.object(simctl, "download") as dl, \
                 unittest.mock.patch.object(simctl, "decompress_image") as dec, \
                 unittest.mock.patch.object(simctl, "cmd_create", return_value=0) as create:
                rc = simctl.cmd_install(argparse.Namespace(dry_run=False, force=False))
            self.assertEqual(rc, 0)
            dl.assert_called_once_with(
                ["https://example.com/bliss-vanilla-15.qcow2.zst"],
                runtime / "images" / "bliss-vanilla-15.qcow2.zst", "ab" * 32)
            dec.assert_called_once_with(runtime / "images" / "bliss-vanilla-15.qcow2.zst",
                                        runtime / "images" / "bliss-vanilla-15.qcow2")
            create.assert_called_once()

    def test_start_qcow2_ignores_install_flag(self):
        import argparse, io, contextlib
        vm = dict(VM, image="bliss-vanilla-15", image_kind="qcow2", installed=True)
        out = io.StringIO()
        with unittest.mock.patch.object(simctl, "load_manifest", return_value=QCOW2_MANIFEST), \
             unittest.mock.patch.object(simctl, "load_vm", return_value=vm), \
             unittest.mock.patch.object(simctl, "find_qemu", return_value=Path("qemu")), \
             unittest.mock.patch.object(simctl, "pid_alive", return_value=False), \
             unittest.mock.patch.object(simctl, "read_pid", return_value=None), \
             contextlib.redirect_stdout(out):
            rc = simctl.cmd_start(argparse.Namespace(
                name="Lite_Android_12", install=True, headless=False, dry_run=True))
        self.assertEqual(rc, 0)
        self.assertNotIn("-cdrom", out.getvalue())
        self.assertIn("order=c", out.getvalue())


class TestDecompress(unittest.TestCase):
    def test_plain_qcow2_passthrough_copy(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            src, dest = Path(d) / "a.qcow2", Path(d) / "base.qcow2"
            src.write_bytes(b"qcow2-data")
            simctl.decompress_image(src, dest)
            self.assertEqual(dest.read_bytes(), b"qcow2-data")

    def test_zst_via_binary(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            src, dest = Path(d) / "a.qcow2.zst", Path(d) / "a.qcow2"
            src.write_bytes(b"compressed")
            def fake_run(cmd, **kw):
                Path(cmd[cmd.index("-o") + 1]).write_bytes(b"raw")
                return unittest.mock.Mock(returncode=0)
            with unittest.mock.patch.object(simctl, "_stdlib_zstd", return_value=None), \
                 unittest.mock.patch.object(simctl, "find_zstd", return_value=Path("/usr/bin/zstd")), \
                 unittest.mock.patch.object(simctl.subprocess, "run", side_effect=fake_run) as run:
                simctl.decompress_image(src, dest)
            self.assertEqual(dest.read_bytes(), b"raw")
            cmd = run.call_args[0][0]
            self.assertEqual(cmd[:3], ["/usr/bin/zstd", "-d", "-f"])
            self.assertIn(str(src), cmd)

    def test_zst_via_stdlib(self):
        import io, tempfile
        fake = unittest.mock.Mock()
        fake.ZstdFile = lambda src, mode: io.BytesIO(b"raw-stdlib")
        with tempfile.TemporaryDirectory() as d:
            src, dest = Path(d) / "a.qcow2.zst", Path(d) / "a.qcow2"
            src.write_bytes(b"compressed")
            with unittest.mock.patch.object(simctl, "_stdlib_zstd", return_value=fake):
                simctl.decompress_image(src, dest)
            self.assertEqual(dest.read_bytes(), b"raw-stdlib")

    def test_zst_missing_raises_clear_error(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            src, dest = Path(d) / "a.qcow2.zst", Path(d) / "a.qcow2"
            src.write_bytes(b"compressed")
            with unittest.mock.patch.object(simctl, "_stdlib_zstd", return_value=None), \
                 unittest.mock.patch.object(simctl, "find_zstd", return_value=None):
                with self.assertRaises(SystemExit) as ctx:
                    simctl.decompress_image(src, dest)
            self.assertIn("no zstd available", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
