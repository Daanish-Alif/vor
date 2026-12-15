"""Paired devices, pairing codes, lockout, and TLS for the VÖR server."""
from __future__ import annotations

import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import ssl
import subprocess
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _atomic_write(path: Path, data: dict) -> None:
    """Write *data* as JSON to *path* atomically with mode 600."""
    tmp = path.with_suffix(".tmp")
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, path)
    os.chmod(path, 0o600)


def _load(path: Path) -> dict:
    if not path.exists():
        return {"devices": []}
    with open(path, encoding="utf-8") as f:
        return json.load(f)


# ---------------------------------------------------------------------------
# Devices
# ---------------------------------------------------------------------------

_PAIR_CHARS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
_PAIR_RE = re.compile(r"[A-Z2-9]{8}")


class Devices:
    """Thread-safe device registry backed by *folder*/devices.json."""

    def __init__(self, folder: Path) -> None:
        self._folder = folder
        self._path = folder / "devices.json"
        self._lock = threading.Lock()
        # pairing state (in memory only)
        self._code: str | None = None
        self._code_expiry: float | None = None
        self._code_failures: int = 0
        # last_seen throttle: device_id -> epoch of last persist
        self._last_seen_persist: dict[str, float] = {}

        folder.mkdir(mode=0o700, parents=True, exist_ok=True)

    # -- persistence --------------------------------------------------------

    def _load(self) -> dict:
        return _load(self._path)

    def _save(self, data: dict) -> None:
        _atomic_write(self._path, data)

    # -- public API ---------------------------------------------------------

    def add(self, name: str, kind: str) -> tuple[dict, str]:
        """Register a new device or app.  Returns *(entry_without_hash, key)*."""
        name = name.strip()
        if not name or len(name) > 64 or not name.isprintable():
            raise ValueError("name must be 1-64 printable characters")
        if kind not in ("device", "app"):
            raise ValueError("kind must be 'device' or 'app'")

        key = "vor-" + secrets.token_urlsafe(32)
        key_hash = hashlib.sha256(key.encode()).hexdigest()
        entry: dict[str, Any] = {
            "id": secrets.token_hex(4),
            "name": name,
            "kind": kind,
            "key_sha256": key_hash,
            "created": _now_iso(),
            "last_seen": None,
        }

        with self._lock:
            data = self._load()
            data["devices"].append(entry)
            self._save(data)

        return self._public(entry), key

    def remove(self, device_id: str) -> bool:
        """Remove a device by *id*.  Returns True if it existed."""
        with self._lock:
            data = self._load()
            before = len(data["devices"])
            data["devices"] = [d for d in data["devices"] if d["id"] != device_id]
            if len(data["devices"]) == before:
                return False
            self._save(data)
        return True

    def list(self) -> list[dict]:
        """All entries without key hashes, newest first."""
        with self._lock:
            data = self._load()
        entries = [self._public(d) for d in data["devices"]]
        entries.sort(key=lambda e: e["created"], reverse=True)
        return entries

    def count(self) -> int:
        with self._lock:
            data = self._load()
        return len(data["devices"])

    def match(self, given: str) -> dict | None:
        """Return the entry whose hash matches *given*, or None.

        Checks every stored hash (no early exit) to avoid timing leaks.
        Persists *last_seen* at most once per 60 s per device.
        """
        given_hash = hashlib.sha256(given.encode()).hexdigest()
        matched_id: str | None = None
        matched_entry: dict | None = None

        with self._lock:
            data = self._load()
            for d in data["devices"]:
                if hmac.compare_digest(given_hash, d["key_sha256"]):
                    matched_id = d["id"]
                    matched_entry = d
                    # update last_seen in memory
                    d["last_seen"] = _now_iso()

            if matched_id is not None:
                now = time.monotonic()
                last = self._last_seen_persist.get(matched_id, 0.0)
                if now - last >= 60:
                    self._save(data)
                    self._last_seen_persist[matched_id] = now

        return self._public(matched_entry) if matched_entry else None

    # -- pairing codes ------------------------------------------------------

    def new_code(self, ttl: int = 600) -> tuple[str, float]:
        """Create a fresh pairing code.  Returns *(code, expires_epoch)*."""
        raw = "".join(secrets.choice(_PAIR_CHARS) for _ in range(8))
        code = raw[:4] + "-" + raw[4:]
        expires = time.time() + ttl
        with self._lock:
            self._code = code
            self._code_expiry = expires
            self._code_failures = 0
        return code, expires

    def pair(self, code: str, name: str, peer: str) -> tuple[dict, str]:
        """Consume a pairing code and register a device.

        *peer* is used for lockout accounting (caller must supply).
        Raises ValueError on invalid / expired / cancelled codes.
        """
        # normalise: strip dashes/spaces, upper-case
        normalised = code.upper().replace("-", "").replace(" ", "")
        if not _PAIR_RE.fullmatch(normalised) or len(normalised) != 8:
            normalised = ""  # force mismatch

        with self._lock:
            if self._code is None:
                raise ValueError("no active pairing code: create one in Settings")
            if self._code_expiry is not None and time.time() > self._code_expiry:
                self._code = None
                self._code_expiry = None
                raise ValueError("pairing code has expired: create a new one in Settings")

            # constant-time comparison (normalised form)
            expected = self._code.upper().replace("-", "")
            if not hmac.compare_digest(normalised, expected):
                self._code_failures += 1
                if self._code_failures >= 5:
                    self._code = None
                    self._code_expiry = None
                    self._code_failures = 0
                    raise ValueError("too many wrong codes: create a new one in Settings")
                raise ValueError("wrong pairing code")

            # code is valid – consume it
            self._code = None
            self._code_expiry = None
            self._code_failures = 0

        entry, key = self.add(name, "device")
        return entry, key

    def code_status(self) -> dict:
        """Return ``{"active": bool, "expires": epoch | None}``."""
        with self._lock:
            active = self._code is not None and (
                self._code_expiry is None or time.time() <= self._code_expiry
            )
            expires = self._code_expiry if active else None
        return {"active": active, "expires": expires}

    # -- internal -----------------------------------------------------------

    @staticmethod
    def _public(entry: dict) -> dict:
        """Entry dict without the hash."""
        return {k: v for k, v in entry.items() if k != "key_sha256"}


# ---------------------------------------------------------------------------
# Lockout
# ---------------------------------------------------------------------------

class Lockout:
    """Sliding-window failure tracker with automatic blocking.

    Thread-safe.  Keeps at most *max_peers* (4096) peers; the oldest are
    evicted first.
    """

    _MAX_PEERS = 4096

    def __init__(self, limit: int = 10, window: int = 600, block: int = 900) -> None:
        self._limit = limit
        self._window = window
        self._block = block
        self._lock = threading.Lock()
        # peer -> list of failure timestamps (monotonic)
        self._failures: dict[str, list[float]] = {}

    def failure(self, peer: str) -> None:
        """Record a failed attempt from *peer*."""
        now = time.monotonic()
        with self._lock:
            times = self._failures.setdefault(peer, [])
            times.append(now)
            # prune outside window
            cutoff = now - self._window
            self._failures[peer] = [t for t in times if t > cutoff]
            # evict oldest peers when over capacity
            if len(self._failures) > self._MAX_PEERS:
                # sort by most-recent failure, keep the newest peers
                ranked = sorted(
                    self._failures.items(),
                    key=lambda kv: kv[1][-1] if kv[1] else 0,
                    reverse=True,
                )
                self._failures = dict(ranked[: self._MAX_PEERS])

    def blocked(self, peer: str) -> float:
        """Seconds remaining in a block, or 0 if not blocked."""
        now = time.monotonic()
        with self._lock:
            times = self._failures.get(peer)
            if not times:
                return 0.0
            # prune outside window
            cutoff = now - self._window
            times = [t for t in times if t > cutoff]
            if len(times) < self._limit:
                return 0.0
            # blocked from last failure for *block* seconds
            last = times[-1]
            remaining = last + self._block - now
            return max(0.0, remaining)

    def success(self, peer: str) -> None:
        """Clear all recorded failures for *peer*."""
        with self._lock:
            self._failures.pop(peer, None)


# ---------------------------------------------------------------------------
# TLS helpers
# ---------------------------------------------------------------------------

def ensure_certificate(folder: Path, names: list[str]) -> tuple[Path, Path, str]:
    """Return *(cert_path, key_path, fingerprint)*, generating them if needed."""
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    cert_path = folder / "tls-cert.pem"
    key_path = folder / "tls-key.pem"

    if not (cert_path.exists() and key_path.exists()):
        # build subjectAltName
        san_parts: list[str] = []
        for n in names or ["localhost", "127.0.0.1"]:
            try:
                ipaddress.ip_address(n)
                san_parts.append(f"IP:{n}")
            except ValueError:
                san_parts.append(f"DNS:{n}")
        san = ",".join(san_parts)

        cmd = [
            "openssl", "req", "-x509", "-newkey", "ec",
            "-pkeyopt", "ec_paramgen_curve:prime256v1",
            "-nodes", "-days", "3650",
            "-subj", "/CN=vor-server",
            "-addext", f"subjectAltName={san}",
            "-keyout", str(key_path),
            "-out", str(cert_path),
        ]
        old = os.umask(0o077)                   # the key file is private from its first byte
        try:
            subprocess.run(cmd, check=True, capture_output=True, text=True)
        except FileNotFoundError:
            raise ValueError("openssl is needed for HTTPS: install it") from None
        except subprocess.CalledProcessError as e:
            raise ValueError(f"openssl could not make the certificate: {(e.stderr or '').strip()[-300:]}") from None
        finally:
            os.umask(old)

        os.chmod(key_path, 0o600)
        os.chmod(cert_path, 0o600)

    return cert_path, key_path, fingerprint(cert_path)


def fingerprint(cert_path: Path) -> str:
    """``sha256:<hex>`` of the DER-encoded certificate."""
    pem = cert_path.read_text(encoding="utf-8")
    der = ssl.PEM_cert_to_DER_cert(pem)
    return "sha256:" + hashlib.sha256(der).hexdigest()


def short_fingerprint(fp: str) -> str:
    """First 16 hex chars of *fp* grouped by 4 with ':' separators."""
    # strip the algorithm prefix if present
    hex_part = fp.split(":", 1)[-1] if ":" in fp else fp
    chars = hex_part[:16]
    return ":".join(chars[i : i + 4] for i in range(0, len(chars), 4))


def tls_context(cert: Path, key: Path) -> ssl.SSLContext:
    """Server-side TLS context requiring at least TLS 1.2."""
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(str(cert), str(key))
    return ctx
