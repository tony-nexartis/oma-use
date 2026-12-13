#!/usr/bin/env python3
"""Kernel-backed privacy shield gate for oma-use capture and input commands.

Checks:
1. Live flock(LOCK_EX | LOCK_NB) on /run/user/<uid>/omarchy/privacy-shield.d/*.lock
   using the kernel UID (never bypassable via caller environment variables).
   A stale .lock file whose holder died (e.g. SIGKILL) acquires and releases flock
   immediately and does NOT permanently wedge oma-use.
2. Optional Unix domain socket JSON-RPC query (`privacy.status`) on
   /run/user/<uid>/omarchy/mesh.sock and/or $OMARCHY_MESH_SOCK when the socket
   exists, is owned by the current UID, and has mode 0600. Fail-open ONLY when no
   socket exists; fail-closed if active, errored, refused, or timed out.
"""

from __future__ import annotations

import argparse
import errno
import fcntl
import json
import os
import socket
import stat
import sys
import time
from pathlib import Path

EXIT_ALLOWED = 0
EXIT_BLOCKED = 126
DEFAULT_RPC_TIMEOUT = 0.35
MAX_RPC_BYTES = 65536
RPC_REQUEST = b'{"jsonrpc":"2.0","id":1,"method":"privacy.status","params":{}}\n'


def default_lock_dir() -> Path:
    """Hardcoded kernel-UID runtime lock directory (never caller-overridable)."""
    return Path(f"/run/user/{os.getuid()}/omarchy/privacy-shield.d")


def default_mesh_sockets() -> list[Path]:
    """Return hardcoded UID mesh socket plus optional $OMARCHY_MESH_SOCK.

    Always includes the hardcoded UID socket first so setting OMARCHY_MESH_SOCK
    to a bogus path cannot bypass an active system mesh socket.
    """
    uid_sock = Path(f"/run/user/{os.getuid()}/omarchy/mesh.sock")
    socks = [uid_sock]
    env_sock = os.environ.get("OMARCHY_MESH_SOCK", "").strip()
    if env_sock:
        p = Path(env_sock)
        if p != uid_sock:
            socks.append(p)
    return socks


def check_lock_dir(lock_dir: Path) -> dict:
    active_locks: list[str] = []
    stale_locks: list[str] = []
    errors: list[str] = []

    try:
        dir_st = os.lstat(str(lock_dir))
    except FileNotFoundError:
        return {"active": False, "activeLocks": [], "staleLocks": [], "errors": []}
    except OSError as exc:
        # Lock directory or parent exists but cannot be inspected (e.g. 0000 dir / non-dir parent) -> fail closed
        return {
            "active": True,
            "reason": "lock_dir_unreadable",
            "activeLocks": [],
            "staleLocks": [],
            "errors": [str(exc)],
        }

    if not stat.S_ISDIR(dir_st.st_mode):
        return {
            "active": True,
            "reason": "lock_dir_invalid",
            "activeLocks": [],
            "staleLocks": [],
            "errors": [f"{lock_dir} is not a real directory"],
        }

    try:
        entries = sorted(lock_dir.iterdir(), key=lambda p: p.name)
    except FileNotFoundError:
        return {"active": False, "activeLocks": [], "staleLocks": [], "errors": []}
    except OSError as exc:
        # Lock directory exists but cannot be listed -> fail closed
        return {
            "active": True,
            "reason": "lock_dir_unreadable",
            "activeLocks": [],
            "staleLocks": [],
            "errors": [str(exc)],
        }

    for entry in entries:
        if not entry.name.endswith(".lock"):
            continue
        fd = -1
        try:
            fd = os.open(str(entry), os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        except FileNotFoundError:
            # Lock file disappeared concurrently
            continue
        except OSError as exc:
            # Symlink or unreadable lock file -> fail closed
            errors.append(f"{entry.name}: {exc}")
            active_locks.append(entry.name)
            continue

        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                errors.append(f"{entry.name}: not a regular file")
                active_locks.append(entry.name)
                continue
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                active_locks.append(entry.name)
            except OSError as exc:
                if exc.errno in (errno.EWOULDBLOCK, errno.EAGAIN):
                    active_locks.append(entry.name)
                else:
                    errors.append(f"{entry.name}: {exc}")
                    active_locks.append(entry.name)
            else:
                # Lock acquired immediately -> no live holder (stale lock file)
                try:
                    fcntl.flock(fd, fcntl.LOCK_UN)
                except OSError:
                    pass
                stale_locks.append(entry.name)
        finally:
            try:
                os.close(fd)
            except OSError:
                pass

    res = {
        "active": len(active_locks) > 0,
        "activeLocks": active_locks,
        "staleLocks": stale_locks,
        "errors": errors,
    }
    if active_locks:
        res["reason"] = "lock_unreadable" if errors else "live_flock"
    return res


def query_mesh_socket(
    sock_path: Path,
    timeout: float = DEFAULT_RPC_TIMEOUT,
    strict_hardcoded: bool = False,
) -> dict:
    try:
        st = os.lstat(str(sock_path))
    except FileNotFoundError:
        return {"present": False, "active": False, "reason": "no_socket"}
    except OSError as exc:
        return {"present": True, "active": True, "reason": "mesh_stat_error", "error": str(exc)}

    if not stat.S_ISSOCK(st.st_mode):
        if strict_hardcoded:
            return {"present": True, "active": True, "reason": "mesh_not_a_socket"}
        return {"present": True, "active": False, "reason": "not_a_socket"}

    uid = os.getuid()
    mode = stat.S_IMODE(st.st_mode)
    if st.st_uid != uid or mode != 0o600:
        if strict_hardcoded:
            return {
                "present": True,
                "active": True,
                "reason": "mesh_untrusted_permissions",
                "uid": st.st_uid,
                "mode": oct(mode),
            }
        return {
            "present": True,
            "active": False,
            "reason": "socket_untrusted_permissions",
            "uid": st.st_uid,
            "mode": oct(mode),
        }

    deadline = time.monotonic() + max(0.05, float(timeout))
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        rem = deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("timed out before connect")
        s.settimeout(max(0.001, rem))
        s.connect(str(sock_path))

        rem = deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("timed out before send")
        s.settimeout(max(0.001, rem))
        s.sendall(RPC_REQUEST)
        try:
            s.shutdown(socket.SHUT_WR)
        except OSError:
            pass

        chunks = bytearray()
        while len(chunks) < MAX_RPC_BYTES:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError("timed out reading privacy.status response")
            s.settimeout(max(0.001, rem))
            data = s.recv(min(4096, MAX_RPC_BYTES - len(chunks)))
            if not data:
                break
            chunks.extend(data)
            if b"\n" in data:
                break
    except (TimeoutError, socket.timeout) as exc:
        return {"present": True, "active": True, "reason": "mesh_timeout", "error": str(exc)}
    except OSError as exc:
        return {"present": True, "active": True, "reason": "mesh_connect_failed", "error": str(exc)}
    finally:
        try:
            s.close()
        except OSError:
            pass

    raw = bytes(chunks).strip()
    if not raw:
        return {"present": True, "active": True, "reason": "mesh_empty_response"}

    line = raw.splitlines()[0]
    try:
        resp = json.loads(line.decode("utf-8"))
    except Exception as exc:
        return {"present": True, "active": True, "reason": "mesh_invalid_json", "error": str(exc)}

    if not isinstance(resp, dict):
        return {"present": True, "active": True, "reason": "mesh_invalid_response"}
    if resp.get("error") is not None:
        return {"present": True, "active": True, "reason": "mesh_rpc_error", "error": str(resp["error"])}

    result = resp.get("result")
    if isinstance(result, dict) and "shield_active" in result:
        val = result["shield_active"]
    elif "shield_active" in resp:
        val = resp["shield_active"]
    else:
        return {"present": True, "active": True, "reason": "mesh_missing_shield_active"}

    if not isinstance(val, bool):
        return {"present": True, "active": True, "reason": "mesh_invalid_shield_active"}

    return {
        "present": True,
        "active": val,
        "reason": "mesh_shield_active" if val else "mesh_clear",
    }


def check_privacy_shield(
    lock_dir: Path | str | None = None,
    mesh_socks: list[Path | str] | None = None,
    timeout: float = DEFAULT_RPC_TIMEOUT,
    hardcoded_uid_sock: Path | str | None = None,
) -> dict:
    ldir = Path(lock_dir) if lock_dir is not None else default_lock_dir()
    uid_sock = Path(hardcoded_uid_sock) if hardcoded_uid_sock is not None else Path(f"/run/user/{os.getuid()}/omarchy/mesh.sock")
    socks = [Path(p) for p in mesh_socks] if mesh_socks is not None else default_mesh_sockets()

    lock_res = check_lock_dir(ldir)
    if lock_res["active"]:
        return {
            "shieldActive": True,
            "reason": lock_res.get("reason", "live_flock"),
            "lockDir": str(ldir),
            "activeLocks": lock_res["activeLocks"],
            "staleLocks": lock_res["staleLocks"],
            "meshChecked": False,
        }

    mesh_results = []
    for sp in socks:
        mres = query_mesh_socket(sp, timeout=timeout, strict_hardcoded=(sp == uid_sock))
        mesh_results.append({"socket": str(sp), **mres})
        if mres["active"]:
            return {
                "shieldActive": True,
                "reason": mres.get("reason", "mesh_shield_active"),
                "lockDir": str(ldir),
                "activeLocks": [],
                "staleLocks": lock_res["staleLocks"],
                "meshChecked": True,
                "meshSocket": str(sp),
                "mesh": mesh_results,
            }

    return {
        "shieldActive": False,
        "reason": "clear",
        "lockDir": str(ldir),
        "activeLocks": [],
        "staleLocks": lock_res["staleLocks"],
        "meshChecked": any(m["present"] for m in mesh_results),
        "mesh": mesh_results,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="oma-use-privacy")
    ap.add_argument("action", nargs="?", choices=["check", "status"], default="check")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--timeout", type=float, default=DEFAULT_RPC_TIMEOUT)
    args = ap.parse_args(argv)

    # Always resolve kernel UID hardcoded paths on CLI (no caller env bypass).
    res = check_privacy_shield(timeout=args.timeout)
    blocked = bool(res["shieldActive"])

    if args.action == "status":
        if args.json:
            print(json.dumps(res))
        else:
            state = "ACTIVE" if blocked else "inactive"
            print(f"privacy-shield: {state} (reason={res['reason']})")
        return EXIT_BLOCKED if blocked else EXIT_ALLOWED

    if blocked:
        detail = res["reason"]
        if res.get("activeLocks"):
            detail = f"{detail}: {', '.join(res['activeLocks'])}"
        elif res.get("meshSocket"):
            detail = f"{detail}: {res['meshSocket']}"
        if args.json:
            print(
                json.dumps(
                    {
                        "ok": False,
                        "code": "privacy_shield_active",
                        "exitCode": EXIT_BLOCKED,
                        "error": f"oma-use: blocked by active privacy shield ({detail})",
                        "details": res,
                    }
                ),
                file=sys.stderr,
            )
        else:
            print(f"oma-use: blocked by active privacy shield ({detail})", file=sys.stderr)
        return EXIT_BLOCKED

    if args.json:
        print(json.dumps({"ok": True, "shieldActive": False}))
    return EXIT_ALLOWED


if __name__ == "__main__":
    sys.exit(main())
