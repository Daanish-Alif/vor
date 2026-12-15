#!/usr/bin/env python3
"""VÖR client link — pair with a VÖR server and proxy local requests to it.

Usage:
    vor_link.py pair --server URL --code CODE [--name NAME] [--port PORT]
    vor_link.py serve
    vor_link.py status
    vor_link.py install-service
    vor_link.py unpair

Settings are stored in ${XDG_CONFIG_HOME:-~/.config}/vor/link.json (mode 600).
The link listens on 127.0.0.1 only and forwards every request to the remote
server over a pinned TLS connection.  The API key is never printed.
"""

from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

def _log(msg: str) -> None:
    """Log to stderr."""
    print(msg, file=sys.stderr)


def _config_dir() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME", "")
    if not base:
        base = os.path.join(Path.home(), ".config")
    return Path(base) / "vor"


def _link_path() -> Path:
    return _config_dir() / "link.json"


def _load_link() -> dict[str, Any]:
    p = _link_path()
    if not p.exists():
        _log("not paired: run vor_link.py pair ...")
        sys.exit(1)
    return json.loads(p.read_text())


def _save_link(data: dict[str, Any]) -> None:
    """Write link.json atomically with mode 600, folder mode 700."""
    d = _config_dir()
    d.mkdir(parents=True, exist_ok=True)
    os.chmod(d, 0o700)
    tmp = d / "link.json.tmp"
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, json.dumps(data, indent=2).encode())
    finally:
        os.close(fd)
    tmp.replace(d / "link.json")


def _short_fp(fp: str) -> str:
    """Short fingerprint: first 16 hex chars grouped by 4 with ':'."""
    # fp is like 'sha256:<hex>'
    hex_part = fp.split(":", 1)[1] if ":" in fp else fp
    h = hex_part[:16]
    return ":".join(h[i:i + 4] for i in range(0, len(h), 4))


def _cert_fingerprint(sock: ssl.SSLSocket) -> str:
    """Return 'sha256:<hex>' of the peer certificate."""
    der = sock.getpeercert(binary_form=True)
    if der is None:
        raise RuntimeError("no peer certificate available")
    return "sha256:" + hashlib.sha256(der).hexdigest()


# ---------------------------------------------------------------------------
# pinned TLS connection
# ---------------------------------------------------------------------------

def connect(server: str, fingerprint: str | None = None,
            key: str | None = None, timeout: float = 7200) -> http.client.HTTPSConnection:
    """Open a pinned TLS connection to *server*.

    *server* is like 'https://host:port'.  If *fingerprint* is given the
    server certificate is verified against it.
    """
    parsed = urllib.parse.urlparse(server)
    host = parsed.hostname or "localhost"
    port = parsed.port or 443

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

    conn = http.client.HTTPSConnection(host, port, context=ctx, timeout=timeout)
    conn.connect()

    if fingerprint is not None:
        sock: ssl.SSLSocket = conn.sock  # type: ignore[assignment]
        actual = _cert_fingerprint(sock)
        if actual != fingerprint:
            conn.close()
            raise RuntimeError(
                f"the server's certificate changed "
                f"(expected {_short_fp(fingerprint)}, got {_short_fp(actual)}): "
                f"someone may be in between; pair again only if you know why it changed"
            )

    if key is not None:
        conn._headers = {"Authorization": f"Bearer {key}"}  # type: ignore[attr-defined]

    return conn


# ---------------------------------------------------------------------------
# headers to strip when proxying
# ---------------------------------------------------------------------------

_STRIP_REQ = frozenset({
    "host", "connection", "keep-alive", "proxy-connection",
    "proxy-authorization", "transfer-encoding", "te", "upgrade",
    "content-length", "authorization", "x-api-key",
})

_STRIP_RESP = frozenset({
    "connection", "keep-alive", "transfer-encoding", "content-length",
})


# ---------------------------------------------------------------------------
# subcommand: pair
# ---------------------------------------------------------------------------

def cmd_pair(args: argparse.Namespace) -> None:
    server = args.server.rstrip("/")
    if not server.startswith("https://"):
        _log("server URL must start with https://")
        sys.exit(1)

    name = args.name or socket.gethostname()
    port = args.port

    # Connect without pin to read the certificate fingerprint.
    conn = connect(server, fingerprint=None)
    sock: ssl.SSLSocket = conn.sock  # type: ignore[assignment]
    cert_fp = _cert_fingerprint(sock)

    # POST /api/pair
    body = json.dumps({"code": args.code, "name": name})
    conn.request("POST", "/api/pair", body=body,
                 headers={"Content-Type": "application/json",
                          "Content-Length": str(len(body))})
    resp = conn.getresponse()
    resp_body = resp.read().decode()

    if resp.status >= 400:
        try:
            err = json.loads(resp_body)
            msg = err.get("error", {}).get("message", resp_body)
        except Exception:
            msg = resp_body
        _log(f"pair failed (HTTP {resp.status}): {msg}")
        sys.exit(1)

    data = json.loads(resp_body)
    key: str = data["key"]
    resp_fp: str | None = data.get("fingerprint")

    # If the server returned a fingerprint, verify it matches what we saw.
    if resp_fp and resp_fp != cert_fp:
        _log("fingerprint mismatch: someone may be in between")
        sys.exit(1)

    # Use the fingerprint from the response if present, otherwise the cert one.
    final_fp = resp_fp or cert_fp

    link = {
        "server": server,
        "fingerprint": final_fp,
        "key": key,
        "name": name,
        "port": port,
    }
    _save_link(link)

    _log(f"paired as {name} with {server}")
    _log(f"server fingerprint: {_short_fp(final_fp)}: "
         f"check it matches the one on the server's Settings page")


# ---------------------------------------------------------------------------
# subcommand: serve
# ---------------------------------------------------------------------------

def _read_body(handler: BaseHTTPRequestHandler) -> bytes:
    """Read request body, handling chunked transfer-encoding."""
    te = (handler.headers.get("Transfer-Encoding") or "").lower()
    if "chunked" in te:
        chunks: list[bytes] = []
        while True:
            line = handler.rfile.readline(65536).strip()
            if not line:
                break
            size = int(line, 16)
            if size == 0:
                handler.rfile.readline(65536)  # trailing CRLF
                break
            chunks.append(handler.rfile.read(size))
            handler.rfile.readline(65536)  # CRLF after chunk
        return b"".join(chunks)
    length = int(handler.headers.get("Content-Length", 0))
    if length == 0:
        return b""
    return handler.rfile.read(length)


def _make_handler(link: dict[str, Any]) -> type[BaseHTTPRequestHandler]:
    server_url: str = link["server"]
    fingerprint: str = link["fingerprint"]
    key: str = link["key"]

    class ProxyHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args: Any) -> None:
            _log(fmt % args)

        def _handle(self) -> None:
            body = _read_body(self)

            # Build forwarded headers
            fwd: dict[str, str] = {}
            for hdr, val in self.headers.items():
                if hdr.lower() not in _STRIP_REQ:
                    fwd[hdr] = val
            fwd["Authorization"] = f"Bearer {key}"
            fwd["Content-Length"] = str(len(body))

            try:
                conn = connect(server_url, fingerprint=fingerprint, timeout=7200)
            except Exception as exc:
                self._send_error(502, f"VÖR link: cannot reach {server_url}: {exc}")
                return

            try:
                conn.request(self.command, self.path, body=body, headers=fwd)
                resp = conn.getresponse()
            except Exception as exc:
                conn.close()
                self._send_error(502, f"VÖR link: cannot reach {server_url}: {exc}")
                return

            # Send response status
            self.send_response(resp.status)

            # Forward response headers (minus hop-by-hop)
            for hdr, val in resp.getheaders():
                # never pass on a line break: it could split the response to the app (header injection)
                if hdr.lower() not in _STRIP_RESP and not any(c in hdr + val for c in "\r\n\0"):
                    self.send_header(hdr, val)

            self.send_header("Connection", "close")
            self.end_headers()

            # Stream body — works for SSE via read1
            try:
                while True:
                    chunk = resp.read1(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass

            conn.close()
            self.close_connection = True

        def _send_error(self, code: int, message: str) -> None:
            payload = json.dumps({"error": {"type": "api_error", "message": message}})
            raw = payload.encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(raw)
            self.close_connection = True

        # Register every HTTP method
        def do_GET(self) -> None: self._handle()       # noqa: N802
        def do_POST(self) -> None: self._handle()      # noqa: N802
        def do_PUT(self) -> None: self._handle()       # noqa: N802
        def do_DELETE(self) -> None: self._handle()    # noqa: N802
        def do_PATCH(self) -> None: self._handle()     # noqa: N802
        def do_OPTIONS(self) -> None: self._handle()   # noqa: N802
        def do_HEAD(self) -> None: self._handle()      # noqa: N802

    return ProxyHandler


def cmd_serve(_args: argparse.Namespace) -> None:
    link = _load_link()
    port = link.get("port", 18094)
    handler_cls = _make_handler(link)
    srv = ThreadingHTTPServer(("127.0.0.1", port), handler_cls)
    _log(f"VÖR link listening on 127.0.0.1:{port}")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


# ---------------------------------------------------------------------------
# subcommand: status
# ---------------------------------------------------------------------------

def cmd_status(_args: argparse.Namespace) -> None:
    link = _load_link()
    server: str = link["server"]
    fingerprint: str = link["fingerprint"]
    key: str = link["key"]

    result: dict[str, Any] = {
        "server": server,
        "name": link.get("name", ""),
        "port": link.get("port", 18094),
        "fingerprint": _short_fp(fingerprint),
        "reachable": False,
        "health": None,
    }

    try:
        conn = connect(server, fingerprint=fingerprint, timeout=10)
        conn.request("GET", "/health", headers={"Authorization": f"Bearer {key}"})
        resp = conn.getresponse()
        body = resp.read().decode()
        result["reachable"] = True
        try:
            result["health"] = json.loads(body)
        except json.JSONDecodeError:
            result["health"] = body
        conn.close()
    except Exception as exc:
        result["health"] = {"error": str(exc)}

    print(json.dumps(result, indent=2))


# ---------------------------------------------------------------------------
# subcommand: install-service
# ---------------------------------------------------------------------------

def cmd_install_service(_args: argparse.Namespace) -> None:
    unit_dir = Path.home() / ".config" / "systemd" / "user"
    unit_dir.mkdir(parents=True, exist_ok=True)
    unit_path = unit_dir / "vor-link.service"
    script = os.path.abspath(__file__)
    python = sys.executable

    unit = f"""\
[Unit]
Description=VÖR client link
After=network-online.target

[Service]
ExecStart={python} {script} serve
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
"""
    unit_path.write_text(unit)
    _log(f"wrote {unit_path}")

    if not shutil.which("systemctl"):
        _log("systemctl not found; run the link by hand:")
        _log(f"  {python} {script} serve")
        return

    for cmd in (
        ["systemctl", "--user", "daemon-reload"],
        ["systemctl", "--user", "enable", "--now", "vor-link.service"],
    ):
        try:
            subprocess.run(cmd, check=True, capture_output=True)
        except (subprocess.CalledProcessError, FileNotFoundError) as exc:
            _log(f"systemctl failed ({exc}); run the link by hand:")
            _log(f"  {python} {script} serve")
            return

    _log("vor-link.service installed and started")


# ---------------------------------------------------------------------------
# subcommand: unpair
# ---------------------------------------------------------------------------

def cmd_unpair(_args: argparse.Namespace) -> None:
    p = _link_path()
    if p.exists():
        p.unlink()
        _log(f"removed {p}")
    else:
        _log(f"{p} does not exist; nothing to do")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description="VÖR client link")
    sub = parser.add_subparsers(dest="command")

    # pair
    p_pair = sub.add_parser("pair", help="pair with a VÖR server")
    p_pair.add_argument("--server", required=True, help="server URL (https://host:port)")
    p_pair.add_argument("--code", required=True, help="pairing code")
    p_pair.add_argument("--name", default=None, help="display name (default: hostname)")
    p_pair.add_argument("--port", type=int, default=18094, help="local listen port")

    # serve
    sub.add_parser("serve", help="run the link proxy")

    # status
    sub.add_parser("status", help="show link status")

    # install-service
    sub.add_parser("install-service", help="install systemd user service")

    # unpair
    sub.add_parser("unpair", help="remove local link settings")

    args = parser.parse_args()
    if not args.command:
        parser.print_help()
        sys.exit(1)

    dispatch = {
        "pair": cmd_pair,
        "serve": cmd_serve,
        "status": cmd_status,
        "install-service": cmd_install_service,
        "unpair": cmd_unpair,
    }
    dispatch[args.command](args)


if __name__ == "__main__":
    main()
