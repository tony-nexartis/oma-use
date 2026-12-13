#!/usr/bin/env python3
"""Unit & integration tests for kernel-backed privacy shield gate (lib/oma-use-privacy.py)."""

from __future__ import annotations

import importlib.util
import json
import os
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

REPO_DIR = Path(__file__).resolve().parent.parent
MOD_PATH = REPO_DIR / "lib" / "oma-use-privacy.py"
SPEC = importlib.util.spec_from_file_location("oma_use_privacy", MOD_PATH)
assert SPEC and SPEC.loader
priv = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(priv)


def _start_mock_mesh_server(
    sock_path: Path,
    response: dict | bytes | None,
    mode: int = 0o600,
    delay: float = 0.0,
    received_out: list[bytes] | None = None,
):
    """Run a single-request mock Unix domain JSON-RPC server."""
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    os.chmod(sock_path, mode)
    srv.listen(4)
    ready = threading.Event()

    def serve():
        ready.set()
        try:
            srv.settimeout(3.0)
            conn, _ = srv.accept()
            with conn:
                conn.settimeout(2.0)
                req = conn.recv(4096)
                if received_out is not None:
                    received_out.append(req)
                if delay > 0:
                    time.sleep(delay)
                if response is not None:
                    if isinstance(response, dict):
                        conn.sendall((json.dumps(response) + "\n").encode("utf-8"))
                    else:
                        conn.sendall(response)
        except OSError:
            pass
        finally:
            srv.close()

    t = threading.Thread(target=serve, daemon=True)
    t.start()
    ready.wait(timeout=1.0)
    return t


class TestPrivacyShield(unittest.TestCase):
    def test_live_flock_child_holder_blocks_and_sigkill_unblocks(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)
            lock_file = lock_dir / "session.lock"

            # Spawn a real child process holding flock(LOCK_EX) on session.lock
            holder_code = (
                "import fcntl, sys, time\n"
                "f = open(sys.argv[1], 'w')\n"
                "fcntl.flock(f.fileno(), fcntl.LOCK_EX)\n"
                "print('LOCKED', flush=True)\n"
                "time.sleep(30)\n"
            )
            proc = subprocess.Popen(
                [sys.executable, "-c", holder_code, str(lock_file)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                assert proc.stdout is not None
                line = proc.stdout.readline().strip()
                self.assertEqual(line, "LOCKED")

                # Live flock MUST fail closed
                res = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[])
                self.assertTrue(res["shieldActive"])
                self.assertEqual(res["reason"], "live_flock")
                self.assertEqual(res["activeLocks"], ["session.lock"])

                # Simulate crash (SIGKILL) — .lock file remains on disk, kernel releases flock!
                os.kill(proc.pid, signal.SIGKILL)
                proc.wait(timeout=5)
                self.assertTrue(lock_file.exists())

                # Stale .lock file after SIGKILL MUST NOT wedge!
                res_after = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[])
                self.assertFalse(res_after["shieldActive"])
                self.assertEqual(res_after["reason"], "clear")
                self.assertEqual(res_after["activeLocks"], [])
                self.assertEqual(res_after["staleLocks"], ["session.lock"])
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)
                if proc.stdout is not None:
                    proc.stdout.close()
                if proc.stderr is not None:
                    proc.stderr.close()

    def test_dead_stale_lock_file_does_not_wedge(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)
            (lock_dir / "crashed-daemon.lock").write_text("pid=999999\n")
            (lock_dir / "notes.txt").write_text("ignored non-lock file\n")

            res = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[])
            self.assertFalse(res["shieldActive"])
            self.assertEqual(res["reason"], "clear")
            self.assertEqual(res["staleLocks"], ["crashed-daemon.lock"])

    def test_missing_lock_dir_and_missing_socket_fail_open(self):
        with tempfile.TemporaryDirectory() as td:
            res = priv.check_privacy_shield(
                lock_dir=Path(td) / "nonexistent-locks",
                mesh_socks=[Path(td) / "nonexistent-mesh.sock"],
            )
            self.assertFalse(res["shieldActive"])
            self.assertEqual(res["reason"], "clear")
            self.assertFalse(res["meshChecked"])

    def test_mesh_socket_shield_active_true_and_false(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)

            # 1) shield_active: true -> BLOCK
            sock_true = Path(td) / "mesh-true.sock"
            seen_reqs: list[bytes] = []
            t1 = _start_mock_mesh_server(
                sock_true,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": True}},
                mode=0o600,
                received_out=seen_reqs,
            )
            res_true = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_true], timeout=1.0)
            t1.join(timeout=2.0)
            self.assertTrue(res_true["shieldActive"])
            self.assertEqual(res_true["reason"], "mesh_shield_active")
            self.assertEqual(len(seen_reqs), 1)
            parsed_req = json.loads(seen_reqs[0].decode("utf-8"))
            self.assertEqual(parsed_req["jsonrpc"], "2.0")
            self.assertEqual(parsed_req["method"], "privacy.status")

            # 2) shield_active: false -> ALLOW
            sock_false = Path(td) / "mesh-false.sock"
            t2 = _start_mock_mesh_server(
                sock_false,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": False}},
                mode=0o600,
            )
            res_false = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_false], timeout=1.0)
            t2.join(timeout=2.0)
            self.assertFalse(res_false["shieldActive"])
            self.assertEqual(res_false["reason"], "clear")
            self.assertTrue(res_false["meshChecked"])

    def test_mesh_socket_timeout_refusal_and_permissions(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)

            # 1) Timeout -> fail closed
            sock_slow = Path(td) / "mesh-slow.sock"
            t_slow = _start_mock_mesh_server(
                sock_slow,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": False}},
                mode=0o600,
                delay=0.5,
            )
            res_to = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_slow], timeout=0.1)
            t_slow.join(timeout=2.0)
            self.assertTrue(res_to["shieldActive"])
            self.assertEqual(res_to["reason"], "mesh_timeout")

            # 2) Dead/refusing 0600 socket -> fail closed
            sock_dead = Path(td) / "mesh-dead.sock"
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.bind(str(sock_dead))
            os.chmod(sock_dead, 0o600)
            s.close()
            res_dead = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_dead], timeout=0.3)
            self.assertTrue(res_dead["shieldActive"])
            self.assertEqual(res_dead["reason"], "mesh_connect_failed")

            # 3) JSON-RPC error -> fail closed
            sock_err = Path(td) / "mesh-err.sock"
            t_err = _start_mock_mesh_server(
                sock_err,
                {"jsonrpc": "2.0", "id": 1, "error": {"code": -32000, "message": "locked"}},
                mode=0o600,
            )
            res_err = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_err], timeout=0.5)
            t_err.join(timeout=2.0)
            self.assertTrue(res_err["shieldActive"])
            self.assertEqual(res_err["reason"], "mesh_rpc_error")

            # 4) World-accessible socket (0666) is NOT queried/trusted
            sock_bad_mode = Path(td) / "mesh-0666.sock"
            t_bad = _start_mock_mesh_server(
                sock_bad_mode,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": True}},
                mode=0o666,
            )
            res_bad = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_bad_mode], timeout=0.3)
            # Clean up server thread quickly by connecting once
            try:
                c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                c.settimeout(0.2)
                c.connect(str(sock_bad_mode))
                c.close()
            except OSError:
                pass
            t_bad.join(timeout=1.0)
            self.assertFalse(res_bad["shieldActive"])
            self.assertEqual(res_bad["mesh"][0]["reason"], "socket_untrusted_permissions")

    def test_hardcoded_uid_paths_cannot_be_bypassed_by_env(self):
        uid = os.getuid()
        expected_lock = Path(f"/run/user/{uid}/omarchy/privacy-shield.d")
        expected_sock = Path(f"/run/user/{uid}/omarchy/mesh.sock")
        with mock.patch.dict(
            os.environ,
            {
                "XDG_RUNTIME_DIR": "/tmp/attacker-fake-runtime",
                "OMA_USE_PRIVACY_GUARD": "0",
                "OMA_USE_SKIP_PRIVACY": "1",
                "OMARCHY_MESH_SOCK": "/tmp/fake-mesh.sock",
            },
        ):
            self.assertEqual(priv.default_lock_dir(), expected_lock)
            socks = priv.default_mesh_sockets()
            self.assertEqual(socks[0], expected_sock)
            self.assertEqual(socks[1], Path("/tmp/fake-mesh.sock"))

    def test_cli_check_and_status_with_mesh_socket(self):
        with tempfile.TemporaryDirectory() as td:
            sock_active = Path(td) / "cli-active.sock"
            t1 = _start_mock_mesh_server(
                sock_active,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": True}},
                mode=0o600,
            )
            env = dict(os.environ)
            env["OMARCHY_MESH_SOCK"] = str(sock_active)
            env["OMA_USE_PRIVACY_GUARD"] = "0"  # must have zero effect!
            p1 = subprocess.run(
                [sys.executable, str(MOD_PATH), "check"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            t1.join(timeout=2.0)
            self.assertEqual(p1.returncode, 126)
            self.assertIn("blocked by active privacy shield", p1.stderr)

            sock_clear = Path(td) / "cli-clear.sock"
            t2 = _start_mock_mesh_server(
                sock_clear,
                {"jsonrpc": "2.0", "id": 1, "result": {"shield_active": False}},
                mode=0o600,
            )
            env["OMARCHY_MESH_SOCK"] = str(sock_clear)
            p2 = subprocess.run(
                [sys.executable, str(MOD_PATH), "status", "--json"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            t2.join(timeout=2.0)
            self.assertEqual(p2.returncode, 0, p2.stderr)
            self.assertFalse(json.loads(p2.stdout)["shieldActive"])

    def test_hidden_dotfile_lock_and_invalid_lock_dir_fail_closed(self):
        with tempfile.TemporaryDirectory() as td:
            # 1) Hidden dotfile .shield.lock held with live flock -> MUST fail closed
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)
            dot_lock = lock_dir / ".shield.lock"
            holder_code = (
                "import fcntl, sys, time\n"
                "f = open(sys.argv[1], 'w')\n"
                "fcntl.flock(f.fileno(), fcntl.LOCK_EX)\n"
                "print('LOCKED', flush=True)\n"
                "time.sleep(30)\n"
            )
            proc = subprocess.Popen(
                [sys.executable, "-c", holder_code, str(dot_lock)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                assert proc.stdout is not None
                self.assertEqual(proc.stdout.readline().strip(), "LOCKED")
                res = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[])
                self.assertTrue(res["shieldActive"])
                self.assertEqual(res["reason"], "live_flock")
                self.assertEqual(res["activeLocks"], [".shield.lock"])
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)
                if proc.stdout is not None:
                    proc.stdout.close()
                if proc.stderr is not None:
                    proc.stderr.close()

            # 2) Regular file or symlink in place of lock_dir -> fail closed
            fake_dir_file = Path(td) / "not-a-dir"
            fake_dir_file.write_text("spoof\n")
            res_file = priv.check_privacy_shield(lock_dir=fake_dir_file, mesh_socks=[])
            self.assertTrue(res_file["shieldActive"])
            self.assertEqual(res_file["reason"], "lock_dir_invalid")

            sym_dir = Path(td) / "sym-dir"
            sym_dir.symlink_to(lock_dir)
            res_sym = priv.check_privacy_shield(lock_dir=sym_dir, mesh_socks=[])
            self.assertTrue(res_sym["shieldActive"])
            self.assertEqual(res_sym["reason"], "lock_dir_invalid")

    def test_hardcoded_uid_sock_tampered_regular_file_or_symlink_fails_closed(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)

            # Regular file at hardcoded uid_sock path -> fail closed
            reg = Path(td) / "mesh.sock"
            reg.write_text("not a socket\n")
            os.chmod(reg, 0o600)
            res_reg = priv.check_privacy_shield(
                lock_dir=lock_dir,
                mesh_socks=[reg],
                hardcoded_uid_sock=reg,
            )
            self.assertTrue(res_reg["shieldActive"])
            self.assertEqual(res_reg["reason"], "mesh_not_a_socket")

            # Symlink at hardcoded uid_sock path -> fail closed
            sym = Path(td) / "mesh-sym.sock"
            sym.symlink_to(reg)
            res_sym = priv.check_privacy_shield(
                lock_dir=lock_dir,
                mesh_socks=[sym],
                hardcoded_uid_sock=sym,
            )
            self.assertTrue(res_sym["shieldActive"])
            self.assertEqual(res_sym["reason"], "mesh_not_a_socket")

    def test_trickle_mesh_server_hits_cumulative_deadline(self):
        with tempfile.TemporaryDirectory() as td:
            lock_dir = Path(td) / "privacy-shield.d"
            lock_dir.mkdir(mode=0o700)
            sock_path = Path(td) / "mesh-trickle.sock"
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(str(sock_path))
            os.chmod(sock_path, 0o600)
            srv.listen(2)

            def trickle():
                try:
                    srv.settimeout(2.0)
                    conn, _ = srv.accept()
                    with conn:
                        _ = conn.recv(4096)
                        for _ in range(30):
                            try:
                                conn.sendall(b" ")
                            except OSError:
                                break
                            time.sleep(0.04)
                except OSError:
                    pass
                finally:
                    srv.close()

            t = threading.Thread(target=trickle, daemon=True)
            t.start()
            t0 = time.monotonic()
            res = priv.check_privacy_shield(lock_dir=lock_dir, mesh_socks=[sock_path], timeout=0.15)
            elapsed = time.monotonic() - t0
            t.join(timeout=2.0)
            self.assertTrue(res["shieldActive"])
            self.assertEqual(res["reason"], "mesh_timeout")
            self.assertLess(elapsed, 0.7)


if __name__ == "__main__":
    unittest.main()
