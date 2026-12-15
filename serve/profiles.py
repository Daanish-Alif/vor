"""Launch profiles: what is installed, which one a config file uses, and switching it.

  vor profiles                      the installed profiles; * marks the one the config file uses
  vor profiles show NAME            one profile in full
  vor profiles use NAME             make NAME the config file's profile (takes effect at the next `vor serve`)
  ... [--config FILE]               the config file (default: config.json beside the install, as install.sh writes it)

A profile is profiles/NAME.json in the install folder: the engine settings for one model on one kind of machine. They
all give the same exact weights; they differ in speed and in how they share GPU, RAM and SSD.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from serve import ROOT

STATUS_ORDER = {"default": 0, "auto": 1, "this-machine": 1, "stable": 2, "experimental": 3, "untuned": 4}


def profile_dir(root: Path = ROOT) -> Path:
    return Path(root) / "profiles"


def installed(root: Path = ROOT) -> list[dict]:
    """Every readable profile, best first: {variant, id, status, note, hardware, engine, path}."""
    out = []
    for f in sorted(profile_dir(root).glob("*.json")):
        try:
            p = json.loads(f.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(p, dict) or not isinstance(p.get("engine"), dict):
            continue
        out.append({"variant": p.get("variant") or f.stem, "id": p.get("id", f.stem), "status": p.get("status", "?"),
                    "note": p.get("note", ""), "hardware": p.get("hardware", {}), "engine": p["engine"],
                    "rank_lists": p.get("rank_lists", {}), "path": str(f)})
    return sorted(out, key=lambda p: (STATUS_ORDER.get(p["status"], 9), p["variant"]))


def default_config(root: Path = ROOT) -> Path:
    """config.json beside the versioned install folder (~/.local/share/vor/config.json), else in it."""
    for c in (Path(root).resolve().parent / "config.json", Path(root) / "config.json"):
        if c.exists():
            return c
    return Path(root).resolve().parent / "config.json"


def read_config(path: Path) -> dict:
    try:
        cfg = json.loads(Path(path).read_text(encoding="utf-8"))
    except OSError as e:
        raise ValueError(f"cannot read {path}: {e.strerror or e}") from None
    except ValueError as e:
        raise ValueError(f"{path} is not valid JSON: {e}") from None
    if not isinstance(cfg, dict):
        raise ValueError(f"{path}: expected a JSON object")
    return cfg


def write_config(path: Path, cfg: dict) -> None:
    """Replace the file in one step, so a reader never sees half of it."""
    path = Path(path)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(cfg, indent=1) + "\n", encoding="utf-8")
    tmp.replace(path)


def current(cfg: dict) -> str | None:
    p = (cfg.get("engine") or {}).get("profile")
    if isinstance(p, str) and ("/" in p or p.endswith(".json")):
        return Path(p).stem
    return p


def find(name: str, root: Path = ROOT) -> dict:
    ps = installed(root)
    for p in ps:
        if p["variant"] == name:
            return p
    hits = [p for p in ps if p["id"] == name]
    if len(hits) == 1:
        return hits[0]
    if not hits:
        raise ValueError(f"no profile {name!r}; installed: {', '.join(p['variant'] for p in ps) or 'none'}")
    raise ValueError(f"{name!r} has several variants ({', '.join(p['variant'] for p in hits)}): name one")


def use(name: str, config: Path, root: Path = ROOT) -> tuple[str, str | None]:
    """Make NAME the config file's profile. Returns (new, old)."""
    p = find(name, root)
    cfg = read_config(config)
    old = current(cfg)
    cfg.setdefault("engine", {})["profile"] = p["variant"]
    write_config(config, cfg)
    return p["variant"], old


def hardware_text(h: dict) -> str:
    if not h:
        return ""
    ram = f"{h['ram_gib']} GiB RAM" if "ram_gib" in h else f"{h.get('ram_gb', '?')} GB RAM"
    return f"{h.get('vram_gb', '?')} GB VRAM, {ram}"


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="vor profiles", description="List, show or choose VÖR launch profiles.")
    ap.add_argument("--config", type=Path, help="the config file (default: the one install.sh wrote)")
    sub = ap.add_subparsers(dest="cmd")
    s = sub.add_parser("show", help="one profile in full")
    s.add_argument("name")
    u = sub.add_parser("use", help="make a profile the config file's profile")
    u.add_argument("name")
    a = ap.parse_args(argv)
    config = a.config or default_config()
    try:
        if a.cmd == "show":
            p = find(a.name)
            print(json.dumps(json.loads(Path(p["path"]).read_text(encoding="utf-8")), indent=1))
            return 0
        if a.cmd == "use":
            new, old = use(a.name, config)
            print(f"{config}: profile {old or '(none)'} -> {new}. Restart `vor serve` for it to take effect.")
            return 0
        ps = installed()
        try:
            mine = current(read_config(config))
        except ValueError:
            mine = None
        if not ps:
            print(f"no profiles in {profile_dir()}")
            return 1
        w = max(len(p["variant"]) for p in ps)
        for p in ps:
            mark = "*" if p["variant"] == mine else " "
            print(f"{mark} {p['variant']:{w}}  {p['status']:12}  {hardware_text(p['hardware'])}")
        print(f"\n* = the profile in {config}" if mine else f"\n(no config file at {config})")
        print("Change it: vor profiles use NAME   Details: vor profiles show NAME")
        return 0
    except ValueError as e:
        print(f"vor profiles: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
