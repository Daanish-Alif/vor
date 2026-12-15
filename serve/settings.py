"""The settings page's reads and writes: a few settings of the server's config file, changed from the browser.

Only what a user would change goes through here: the launch profile, the context length, the default for thinking
and temperature, the API key, and whether other devices may connect. Everything else stays in the file. Changes are
written to the same config file `vor serve --config FILE` reads; they take effect when the server restarts (the page
offers that). The handler allows this only from this computer (loopback), or with the API key.
"""
from __future__ import annotations

import json
import os
from pathlib import Path

from serve import ROOT, profiles

CONTEXTS = (32768, 65536, 131072, 262144)
EFFORTS = ("none", "low", "medium", "high")
LOOPBACK = "127.0.0.1"
KEY_FILE = "api-key"           # beside the config file, mode 600: the key never sits in the config itself


def key_file(config: str) -> Path:
    return Path(config).resolve().parent / KEY_FILE


def _own_key(config: str, server: dict) -> bool:
    """The config's api-key-file is the one this page manages (beside the config)."""
    f = server.get("api-key-file")
    return bool(f) and Path(f).expanduser().resolve() == key_file(config)
NETWORK = "0.0.0.0"


def why_read_only(config: str | None) -> str | None:
    """None when the page may change the config file, else why not."""
    if not config:
        return "this server was started without a config file (vor serve --config FILE), so there is nothing to save to"
    if os.environ.get("VOR_STARTED_BY") == "vor-skill":
        return ("this server was started by the VÖR skill for Claude Code, which writes its own settings at each start: "
                "change them in ~/.config/vor/local.json, or stop it and start VÖR with vor serve --config")
    if not os.access(config, os.W_OK):
        return f"{config} is not writable"
    return None


def _model(cfg: dict) -> dict:
    models = cfg.get("models")
    return models[0] if isinstance(models, list) and models and isinstance(models[0], dict) else {}


def paired(config: str | None) -> int:
    """Devices and apps paired with this server (their keys count like an API key for network access)."""
    try:
        return len(json.loads((Path(config).resolve().parent / "security" / "devices.json").read_text())["devices"])
    except (OSError, ValueError, KeyError, TypeError):
        return 0


def read(config: str | None, root: Path = ROOT) -> dict:
    """What the page shows."""
    out = {"config": config, "read_only": why_read_only(config), "profiles": [], "contexts": list(CONTEXTS),
           "efforts": list(EFFORTS)}
    for p in profiles.installed(root):
        out["profiles"].append({"variant": p["variant"], "id": p["id"], "status": p["status"], "note": p["note"],
                                "hardware": profiles.hardware_text(p["hardware"]),
                                "max_context": int(p["engine"].get("max-context", 262144)),
                                "ram_budget_gib": p["engine"].get("resident-budget-gib")})
    if not config:
        return out
    try:
        cfg = profiles.read_config(Path(config))
    except ValueError as e:
        out["read_only"] = str(e)
        return out
    engine, server, model = cfg.get("engine") or {}, cfg.get("server") or {}, _model(cfg)
    out.update(profile=profiles.current(cfg), max_context=engine.get("max-context"),
               reasoning_effort=model.get("reasoning-effort"), temperature=model.get("temperature"),
               ram_budget_gib=engine.get("resident-budget-gib"),
               api_key=bool(server.get("api-key-file")),
               api_key_file=bool(server.get("api-key-file")) and not _own_key(config, server),
               network=server.get("host", LOOPBACK) not in ("127.0.0.1", "localhost", "::1"),
               host=server.get("host", LOOPBACK), port=server.get("port"))
    return out


def write(config: str | None, change: dict, root: Path = ROOT) -> dict:
    """Apply the page's change to the config file. ValueError names what is wrong; nothing is written then."""
    why = why_read_only(config)
    if why:
        raise ValueError(why)
    if not isinstance(change, dict):
        raise ValueError("expected a JSON object")
    known = {"profile", "max_context", "ram_budget_gib", "reasoning_effort", "temperature", "api_key", "network"}
    extra = set(change) - known
    if extra:
        raise ValueError(f"unknown setting(s): {', '.join(sorted(extra))}")
    cfg = profiles.read_config(Path(config))
    engine = cfg.setdefault("engine", {})
    server = cfg.setdefault("server", {})
    models = cfg.get("models")
    if not (isinstance(models, list) and models and isinstance(models[0], dict)):
        raise ValueError(f"{config} has no model entry")
    model = models[0]

    if "profile" in change:
        engine["profile"] = profiles.find(str(change["profile"]), root)["variant"]
    if "max_context" in change:
        v = change["max_context"]
        engine.pop("max-context", None)                 # re-added last: a later engine word wins over the profile's
        if v is not None:
            if not isinstance(v, int) or isinstance(v, bool) or v not in CONTEXTS:
                raise ValueError(f"context: one of {', '.join(map(str, CONTEXTS))}, or null for the profile's own")
            engine["max-context"] = v
    if "ram_budget_gib" in change:
        v = change["ram_budget_gib"]
        engine.pop("resident-budget-gib", None)         # re-added last, like the context
        if v is not None:
            if not isinstance(v, int) or isinstance(v, bool) or not 4 <= v <= 1024:
                raise ValueError("RAM budget: whole GiB from 4 to 1024, or null for the profile's own")
            engine["resident-budget-gib"] = v
    if "reasoning_effort" in change:
        v = change["reasoning_effort"]
        if v is None:
            model.pop("reasoning-effort", None)
        elif v in EFFORTS:
            model["reasoning-effort"] = v
        else:
            raise ValueError(f"thinking: one of {', '.join(EFFORTS)}, or null for the model's default")
    if "temperature" in change:
        v = change["temperature"]
        if v is None:
            model.pop("temperature", None)
        elif isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v <= 2:
            model["temperature"] = round(float(v), 3)
        else:
            raise ValueError("temperature: a number from 0 to 2, or null for the model's default")
    new_key = None                                      # written after every check passed
    if "api_key" in change:
        v = change["api_key"]
        if server.get("api-key-file") and not _own_key(config, server):
            raise ValueError(f"the API key comes from {server['api-key-file']} (api-key-file); change it there")
        if v is None or v == "":
            server.pop("api-key-file", None)
            new_key = ""
        elif isinstance(v, str) and 12 <= len(v) <= 256 and v.isprintable() and not any(c.isspace() for c in v):
            server["api-key-file"] = str(key_file(config))
            new_key = v
        else:
            raise ValueError("API key: 12 to 256 characters, no spaces")
    if "network" in change:
        v = change["network"]
        if not isinstance(v, bool):
            raise ValueError("network: true or false")
        if v and not server.get("api-key-file") and not paired(config):
            raise ValueError("other devices may connect only with an API key or a paired device: add one first")
        server["host"] = NETWORK if v else LOOPBACK
    if not server.get("api-key-file") and not paired(config) and \
            server.get("host", LOOPBACK) not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("other devices may connect only with an API key: set one, or turn network access off")
    # the profile first, the context and RAM budget after it: the engine reads its flags in order and a later one wins
    for k in ("max-context", "resident-budget-gib"):
        if k in engine:
            engine[k] = engine.pop(k)
    staged = None
    if new_key:                                         # staged first; it replaces the key only once the config is saved
        staged = key_file(config).with_name(KEY_FILE + ".new")
        fd = os.open(staged, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            os.fchmod(out.fileno(), 0o600)
            out.write(new_key + "\n")
    try:
        profiles.write_config(Path(config), cfg)
    except OSError:
        if staged:
            staged.unlink(missing_ok=True)
        raise
    if staged:
        staged.replace(key_file(config))
    elif new_key == "":
        key_file(config).unlink(missing_ok=True)
    return read(config, root)
