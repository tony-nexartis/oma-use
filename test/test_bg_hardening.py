#!/usr/bin/env python3
"""Unit tests for Wayland protocol probing and oma-use bg lifecycle diagnostics."""

from __future__ import annotations

import importlib.util
import json
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

REPO_DIR = Path(__file__).resolve().parent.parent
PTR_PATH = REPO_DIR / "lib" / "oma-use-bg-pointer.py"
SPEC = importlib.util.spec_from_file_location("oma_use_bg_pointer", PTR_PATH)
assert SPEC and SPEC.loader
ptr = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ptr)


def _start_mock_wayland_server(sock_path: Path, globals_list: list[tuple[int, str, int]]):
    """Run a one-shot mock Wayland compositor speaking wl_display/wl_registry."""
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    srv.listen(2)

    def serve():
        try:
            srv.settimeout(3.0)
            conn, _ = srv.accept()
            with conn:
                conn.settimeout(2.0)
                # Read client get_registry + sync burst
                _ = conn.recv(4096)
                payload = bytearray()
                for name, iface, ver in globals_list:
                    body = struct.pack("<I", name) + ptr.wl_string(iface) + struct.pack("<I", ver)
                    payload += ptr.wl_msg(2, 0, body)
                # wl_callback(3)::done(op=0, serial=1)
                payload += ptr.wl_msg(3, 0, struct.pack("<I", 1))
                conn.sendall(bytes(payload))
        except OSError:
            pass
        finally:
            srv.close()

    t = threading.Thread(target=serve, daemon=True)
    t.start()
    return t


class TestWaylandProtocolProbe(unittest.TestCase):
    def test_probe_detects_hyprland_057_protocols(self):
        with tempfile.TemporaryDirectory() as td:
            sock_path = Path(td) / "wayland-1"
            t = _start_mock_wayland_server(
                sock_path,
                [
                    (1, "wl_compositor", 6),
                    (2, "ext_image_copy_capture_manager_v1", 1),
                    (3, "ext_foreign_toplevel_image_capture_source_manager_v1", 1),
                    (4, "wp_security_context_manager_v1", 1),
                    (5, "zwlr_virtual_pointer_manager_v1", 2),
                ],
            )
            res = ptr.probe_protocol_summary(str(sock_path), timeout=2.0)
            t.join(timeout=2.0)
            self.assertTrue(res["reachable"])
            self.assertEqual(res["globalCount"], 5)
            self.assertTrue(res["protocols"]["ext_image_copy_capture_v1"])
            self.assertTrue(res["protocols"]["ext_foreign_toplevel_image_capture_source_v1"])
            self.assertTrue(res["protocols"]["wp_security_context_v1"])
            self.assertTrue(res["protocols"]["zwlr_virtual_pointer_v1"])
            self.assertFalse(res["protocols"]["zwlr_screencopy_v1"])
            self.assertEqual(res["versions"]["zwlr_virtual_pointer_v1"], 2)

    def test_probe_cli_json_reachable_and_unreachable(self):
        with tempfile.TemporaryDirectory() as td:
            sock_path = Path(td) / "wayland-test"
            t = _start_mock_wayland_server(
                sock_path,
                [
                    (1, "zwlr_screencopy_manager_v1", 3),
                    (2, "zwp_virtual_keyboard_manager_v1", 1),
                ],
            )
            proc = subprocess.run(
                [sys.executable, str(PTR_PATH), "probe", "--socket", str(sock_path), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            t.join(timeout=2.0)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads(proc.stdout)
            self.assertTrue(data["reachable"])
            self.assertTrue(data["protocols"]["zwlr_screencopy_v1"])
            self.assertTrue(data["protocols"]["zwp_virtual_keyboard_v1"])
            self.assertFalse(data["protocols"]["wp_security_context_v1"])

            # Missing socket exits 1 with structured JSON
            miss = subprocess.run(
                [sys.executable, str(PTR_PATH), "probe", "--socket", str(Path(td) / "missing.sock"), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(miss.returncode, 1)
            mdata = json.loads(miss.stdout)
            self.assertFalse(mdata["reachable"])
            self.assertFalse(mdata["protocols"]["ext_image_copy_capture_v1"])

    def test_probe_cumulative_deadline_caps_trickle_server(self):
        import time

        with tempfile.TemporaryDirectory() as td:
            sock_path = Path(td) / "wayland-trickle"
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(str(sock_path))
            srv.listen(1)

            def trickle():
                try:
                    srv.settimeout(2.0)
                    conn, _ = srv.accept()
                    with conn:
                        _ = conn.recv(4096)
                        # Send 1-byte chunks every 0.05s without wl_callback::done
                        for _ in range(30):
                            try:
                                conn.sendall(b"\x00")
                            except OSError:
                                break
                            time.sleep(0.05)
                except OSError:
                    pass
                finally:
                    srv.close()

            t = threading.Thread(target=trickle, daemon=True)
            t.start()
            t0 = time.monotonic()
            res = ptr.probe_protocol_summary(str(sock_path), timeout=0.2)
            elapsed = time.monotonic() - t0
            t.join(timeout=2.0)
            self.assertFalse(res["reachable"])
            self.assertLess(elapsed, 0.8)


if __name__ == "__main__":
    unittest.main()
