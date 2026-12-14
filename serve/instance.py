"""One VÖR server at a time per user: the run lock, and a status file saying who runs what.

Every way of starting VÖR (`vor serve` by hand, the VÖR Skill CLI, the VÖR Claude Launcher) goes through here, so a
second start finds the first one and says so instead of loading a second engine.

  state folder   $VOR_STATE, else $XDG_STATE_HOME/vor, else ~/.local/state/vor
  run lock       $VOR_LOCK, else <state>/run.lock (flock). A starter that already holds it (the skill runs the server
                 under `flock`) sets VOR_LOCK_HELD=1.
  status file    <state>/serving.json: pid, port, host, profile, config, started_by ($VOR_STARTED_BY, else "hand"),
                 started (epoch seconds). Removed when the server ends.
"""
from __future__ import annotations

import atexit
import json
import os
import time
from pathlib import Path

try:
    import fcntl
except ImportError:                                    # Windows: no flock; the port check still stops a second server
    fcntl = None

_held: list = []                                       # the lock's file stays open for the server's life


def state_dir() -> Path:
    if os.environ.get("VOR_STATE"):
        return Path(os.environ["VOR_STATE"])
    return Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "vor"


def status_file() -> Path:
    return state_dir() / "serving.json"


def _alive(pid) -> bool:
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, TypeError, ValueError):
        return False


def running() -> dict | None:
    """The VÖR server this user runs now, from its status file, or None."""
    try:
        s = json.loads(status_file().read_text())
    except (OSError, ValueError):
        return None
    return s if _alive(s.get("pid")) else None


def profile_of(config: str | None) -> str | None:
    """The `engine.profile` of a server config file (a name, or a path shown by its file name)."""
    if not config:
        return None
    try:
        p = (json.loads(Path(config).read_text()).get("engine") or {}).get("profile")
    except (OSError, ValueError, AttributeError):
        return None
    return Path(p).stem if isinstance(p, str) and ("/" in p or p.endswith(".json")) else p


def describe(s: dict) -> str:
    who = {"hand": "started by hand", "vor-skill": "started by the VÖR skill"}.get(s.get("started_by"), "")
    return (f"profile {s.get('profile') or '?'}, port {s.get('port')}, pid {s.get('pid')}"
            + (f", {who}" if who else ""))


def claim(host: str, port: int, config: str | None) -> str | None:
    """Take the run lock and write the status file. Returns an error message when another VÖR server (or another job
    holding the lock) runs, else None."""
    d = state_dir()
    d.mkdir(parents=True, exist_ok=True)
    if fcntl is not None and os.environ.get("VOR_LOCK_HELD") != "1" and not _held:   # held already: this process
        f = open(os.environ.get("VOR_LOCK") or d / "run.lock", "a")
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            f.close()
            other = running()
            return (f"VÖR is already running ({describe(other)}). Stop it first: Ctrl+C in its window, or "
                    f"`vor-skill stop`." if other else
                    f"another job holds the run lock ({os.environ.get('VOR_LOCK') or d / 'run.lock'}); "
                    f"only one engine runs at a time")
        _held.append(f)
    me = {"pid": os.getpid(), "port": port, "host": host, "profile": profile_of(config),
          "config": str(Path(config).resolve()) if config else None,
          "started_by": os.environ.get("VOR_STARTED_BY") or "hand", "started": round(time.time())}
    tmp = status_file().with_suffix(".tmp")
    tmp.write_text(json.dumps(me, indent=1))
    tmp.replace(status_file())
    atexit.register(release)
    return None


def release() -> None:
    """Remove the status file if it is this process's."""
    try:
        if json.loads(status_file().read_text()).get("pid") == os.getpid():
            status_file().unlink()
    except (OSError, ValueError):
        pass
