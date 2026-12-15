#!/usr/bin/env python3
"""VÖR local inference for Claude Code: a local model served by the VÖR Engine, started on demand.

  vor_local.py ask [-f FILE]... [--max-new N] [--system TEXT] [--think] [--profile P] [PROMPT | -]   answer on stdout
  vor_local.py start --profile P [--switch] [--primary] [--hold-pid PID] | status | stop [--force] | profiles | check

Settings come from ~/.config/vor/local.json (written by integrations/claude-code/install.sh); every key can be
overridden by an environment variable of the same name in capitals with a VOR_ prefix (VOR_MODEL, VOR_PORT, ...).

  home          the VÖR install folder (bin/vor, profiles/, data/)
  model         the .vor model file
  profile       the default profile (c14.1-ctx256k-res32k-vram16gb-ram32gb)
  port          loopback port (8094)
  memory_max    memory cap of the server's systemd scope (27G); "" runs without a scope
  lock          the run lock shared with other GPU jobs (one engine at a time)
  ld_library_path  extra library path for CUDA when it is not installed system-wide
  idle_s        stop the server after this many idle seconds (900)
  remote        URL of a VÖR server on another machine (for example through an SSH tunnel); the skill then never
                starts or stops a server
  api_key       sent as a Bearer token, for a remote server that requires one

The server binds 127.0.0.1 only. Progress goes to stderr; only the model's answer goes to stdout.
"""
import argparse, fcntl, json, os, shutil, signal, subprocess, sys, time, urllib.request
from pathlib import Path

CONFIG = Path(os.environ.get("VOR_CONFIG", Path.home() / ".config/vor/local.json"))
STATE = Path(os.environ.get("VOR_STATE", Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "vor"))
DEFAULTS = {"home": "", "model": "", "profile": "c14.1-ctx256k-res32k-vram16gb-ram32gb", "port": 8094, "memory_max": "27G",
            "lock": str(STATE / "run.lock"), "ld_library_path": "", "idle_s": 900,
            "remote": "", "api_key": ""}


def settings():
    s = dict(DEFAULTS)
    if CONFIG.exists():
        s.update(json.loads(CONFIG.read_text()))
    for k in DEFAULTS:
        v = os.environ.get("VOR_" + k.upper())
        if v is not None:
            s[k] = v
    s["port"], s["idle_s"] = int(s["port"]), int(s["idle_s"])
    return s


S = settings()
HOME = Path(S["home"]).expanduser() if S["home"] else None
REMOTE = S["remote"].rstrip("/")


def base():
    return REMOTE or f"http://127.0.0.1:{S['port']}"


def log(msg):
    print(f"[vor] {msg}", file=sys.stderr, flush=True)


def die(msg):
    sys.exit(f"vor: {msg}")


# ---- profiles -------------------------------------------------------------------------------------------------------

def profile_dir():
    if HOME is None:
        die(f"no VÖR install configured: set \"home\" in {CONFIG} (or run integrations/claude-code/install.sh)")
    return HOME / "profiles"


def profiles():
    out = {}
    for f in sorted(profile_dir().glob("*.json")):
        try:
            p = json.loads(f.read_text())
        except json.JSONDecodeError:
            continue
        out[p.get("variant", f.stem)] = p
    return out


def resolve(name):
    """A profile variant, or a short id (c4.1) when exactly one installed variant has it."""
    ps = profiles()
    if name in ps:
        return name
    hits = [v for v, p in ps.items() if p.get("id") == name]
    if len(hits) == 1:
        return hits[0]
    if S["profile"] in hits:                       # c14.1 with a tuned and an auto (c14.1-auto-…) variant: the configured one
        return S["profile"]
    die(f"unknown profile {name!r}; installed: {', '.join(ps) or 'none'}" if not hits else
        f"profile {name!r} has several variants ({', '.join(hits)}): name one")


def experimental(variant):
    return profiles().get(variant, {}).get("status") == "experimental"


# ---- server state ---------------------------------------------------------------------------------------------------

def state():
    try:
        return json.loads((STATE / "server.json").read_text())
    except Exception:
        return None


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except (ProcessLookupError, TypeError):
        return False


CONFLICT = 3          # exit status: a VÖR server with another profile runs, started outside this skill


def foreign():
    """A VÖR server this skill did not start (`vor serve` by hand), from the server's own status file, or None."""
    try:
        s = json.loads((STATE / "serving.json").read_text())
    except Exception:
        return None
    if s.get("started_by") == "vor-skill" or not alive(s.get("pid")):
        return None
    return s


def stop_foreign(f):
    """End a hand-started server (the user asked for the switch): SIGTERM takes its Ctrl+C path."""
    try:
        os.kill(f["pid"], signal.SIGTERM)
    except ProcessLookupError:
        return
    for _ in range(90):
        if not alive(f["pid"]):
            break
        time.sleep(1)
    else:
        os.kill(f["pid"], signal.SIGKILL)
    for _ in range(120):
        if lock_free():
            break
        time.sleep(1)
    log(f"stopped the hand-started server (profile {f.get('profile')}, pid {f['pid']})")


def http(path, body=None, timeout=10):
    headers = {"Content-Type": "application/json"}
    if S["api_key"]:
        headers["Authorization"] = f"Bearer {S['api_key']}"
    req = urllib.request.Request(f"{base()}{path}",
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read() or b"{}")


def ready():
    try:
        h = http("/health", timeout=5)
        return h.get("loaded") is True and not h.get("loading")
    except Exception:
        return False


def busy():
    try:
        s = http("/slots", timeout=5)
        slots = s if isinstance(s, list) else s.get("slots", [])
        return any(x.get("started") or x.get("state") in ("running", "busy") for x in slots if isinstance(x, dict))
    except Exception:
        return False


def held():
    """A VÖR Claude Launcher session holds the server: its pid in the state folder's `hold` file."""
    try:
        return alive(int((STATE / "hold").read_text().split()[0]))
    except Exception:
        return False


def touch():
    (STATE / "last_use").write_text(str(time.time()))


def lock_free():
    Path(S["lock"]).parent.mkdir(parents=True, exist_ok=True)
    with open(S["lock"], "a") as lk:
        try:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(lk, fcntl.LOCK_UN)
            return True
        except BlockingIOError:
            return False


def guard_prefix():
    """flock on the shared run lock (one engine at a time), and a memory-capped systemd user scope when available."""
    pre = ["flock", "-n", S["lock"]]
    if S["memory_max"] and shutil.which("systemd-run"):
        probe = subprocess.run(["systemd-run", "--user", "--scope", "--quiet", "true"], capture_output=True)
        if probe.returncode == 0:
            return pre + ["systemd-run", "--user", "--scope", "--quiet", "-p", f"MemoryMax={S['memory_max']}",
                          "-p", "MemorySwapMax=0", "-p", "OOMPolicy=kill", "--"]
    log("warning: no systemd user scope here: the server runs without a memory cap")
    return pre


def config_file(variant, primary):
    cfg = {"version": 2,
           "models": [{"model": S["model"], "vision": "off",
                       # primary mode (VÖR Claude Launcher): requests that name no thinking setting get none
                       **({"reasoning-effort": "none"} if primary else {})}],
           "engine": {"profile": variant, "spec": 0},
           "server": {"host": "127.0.0.1", "port": S["port"]}}
    f = STATE / f"{variant}{'-primary' if primary else ''}.json"
    f.write_text(json.dumps(cfg, indent=1))
    return f


def stop(reason="requested"):
    s = state()
    if s and alive(s["pid"]):
        try:
            os.killpg(s["pid"], signal.SIGTERM)
        except ProcessLookupError:
            pass
        for _ in range(90):
            if not alive(s["pid"]):
                break
            time.sleep(1)
        else:
            os.killpg(s["pid"], signal.SIGKILL)
        for _ in range(120):                       # the engine may still be releasing the GPU
            if lock_free():
                break
            time.sleep(1)
        log(f"server stopped ({reason}), profile {s['profile']}")
    (STATE / "server.json").unlink(missing_ok=True)
    return s


def start(variant, timeout=1800, primary=False):
    vor = HOME / "bin/vor"
    if not vor.exists():
        die(f"engine not found: {vor}")
    if not S["model"] or not Path(S["model"]).exists():
        die(f"model file not found: {S['model'] or '(not set)'}; set \"model\" in {CONFIG}")
    if not lock_free():
        die(f"the GPU is busy: another job holds {S['lock']}; try again later")
    cfg = config_file(variant, primary)
    logf = STATE / f"server-{variant}.log"
    env = dict(os.environ)
    if S["ld_library_path"]:
        env["LD_LIBRARY_PATH"] = S["ld_library_path"] + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    cmd = guard_prefix() + [str(vor), "serve", "--config", str(cfg)]
    # the server registers as this skill's (its status file) and does not take the lock `flock` already holds
    env.update(VOR_LOCK_HELD="1", VOR_LOCK=S["lock"], VOR_STARTED_BY="vor-skill", VOR_STATE=str(STATE))
    log(f"starting {variant} (about 15-30 s)...")
    p = subprocess.Popen(cmd, cwd=HOME, env=env, stdout=open(logf, "w"), stderr=subprocess.STDOUT,
                         stdin=subprocess.DEVNULL, start_new_session=True)
    (STATE / "server.json").write_text(json.dumps({"profile": variant, "pid": p.pid, "port": S["port"],
                                                   "started": time.time(), "config": str(cfg), "log": str(logf),
                                                   "primary": primary}))
    touch()
    t0 = time.time()
    while time.time() - t0 < timeout:
        if p.poll() is not None:
            (STATE / "server.json").unlink(missing_ok=True)
            tail = logf.read_text(errors="replace")[-1500:]
            if p.returncode == 1 and not tail.strip():
                die("another job holds the GPU lock; try again later")
            die(f"server exited ({p.returncode}); log {logf}:\n{tail}")
        if ready():
            log(f"ready in {time.time() - t0:.0f} s")
            subprocess.Popen([sys.executable, __file__, "_watchdog"], start_new_session=True, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=open(STATE / "watchdog.log", "a"))
            return
        time.sleep(2)
    stop("start timeout")
    die("server did not become ready in time")


def switch_ok(s, variant, explicit):
    """Anything involving an experimental profile needs an explicit switch; a running request is never interrupted."""
    if busy():
        die(f"the server ({s['profile']}) is serving a request now; not switching. Retry when it finishes.")
    return explicit or not (experimental(s["profile"]) or experimental(variant))


def ensure(variant, switch=False, primary=False):
    f = foreign()
    if f:
        if f.get("profile") == variant:
            log(f"using the running VÖR server ({f.get('profile')}, started by hand, pid {f['pid']})")
            return
        if not switch:
            print(f"vor: VÖR is already running with profile {f.get('profile') or '?'} (started by hand, pid "
                  f"{f['pid']}), not {variant}. Use that profile, or stop it first (Ctrl+C in its window), or pass "
                  f"--switch to stop it and start {variant}.", file=sys.stderr)
            sys.exit(CONFLICT)
        stop_foreign(f)
    s = state()
    if s and alive(s["pid"]) and (s["profile"] != variant or bool(s.get("primary")) != primary):
        if not switch_ok(s, variant, switch or s["profile"] == variant):
            die(f"the server runs {s['profile']}; switching to {variant} needs --switch (or `vor-skill stop`)")
        stop("profile switch")
        s = None
    if not (s and alive(s["pid"]) and ready()):
        if s:
            stop("stale")
        start(variant, primary=primary)
    touch()


def watchdog():
    me = state()
    while True:
        time.sleep(30)
        s = state()
        if not s or not me or s["pid"] != me["pid"] or not alive(s["pid"]):
            return
        try:
            last = float((STATE / "last_use").read_text())
        except Exception:
            last = time.time()
        if busy() or held():
            touch()
            continue
        if time.time() - last > S["idle_s"]:
            stop(f"idle {S['idle_s'] // 60} min")
            return


# ---- commands -------------------------------------------------------------------------------------------------------

def ask(a):
    parts = [f"=== FILE: {f} ===\n{Path(f).read_text(errors='replace').rstrip()}\n" for f in a.file or []]
    prompt = sys.stdin.read() if a.prompt in (None, "-") and not sys.stdin.isatty() else (a.prompt or "")
    if not prompt.strip() and not parts:
        die("nothing to ask")
    user = "\n".join(parts) + ("\n" if parts else "") + prompt
    if REMOTE:
        if a.profile:
            log("--profile ignored: the remote server decides its profile")
        if not ready():
            die(f"the remote server {REMOTE} is not reachable or not loaded")
        ctx = int(http("/health").get("max_context") or 262144)
        variant = None
        exp = False
    else:
        variant = resolve(a.profile or S["profile"])
        ensure(variant, a.switch)
        ctx = int(profiles()[variant]["engine"].get("max-context", 262144))
        exp = experimental(variant)
    n = http("/v1/messages/count_tokens", {"messages": [{"role": "user", "content": user}],
                                           **({"system": a.system} if a.system else {})}, timeout=600).get("input_tokens", 0)
    if n + a.max_new + 64 > ctx:
        die(f"the prompt is {n:,} tokens; with max-new {a.max_new} it exceeds the {ctx:,}-token context (not truncated)")
    log(f"profile {variant or 'remote ' + REMOTE}, prompt {n:,} tokens, max-new {a.max_new}")
    messages = ([{"role": "system", "content": a.system}] if a.system else []) + [{"role": "user", "content": user}]
    body = {"messages": messages, "max_tokens": a.max_new, "temperature": 0, "stream": False,
            "reasoning_budget": -1 if a.think else 0}
    t0 = time.time()
    try:
        r = http("/v1/chat/completions", body, timeout=7200)
    finally:
        if not REMOTE:
            touch()
    content = r["choices"][0]["message"].get("content") or ""
    if a.file and not a.raw and (not exp or a.normalize):
        if exp:
            log("edit-header normalization on an experimental profile; the raw answer is kept in last_raw.txt")
            (STATE / "last_raw.txt").write_text(content)
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from normalize import normalize
        content, changed = normalize(content, set(a.file))
        if changed:
            log(f"edit-header normalization: {len(changed)} bare path line(s) labelled FILE: "
                f"({', '.join(c[2] for c in changed)})")
    print(content)
    u = r.get("usage", {})
    log(f"{u.get('completion_tokens', '?')} tokens in {time.time() - t0:.1f} s; finish {r['choices'][0].get('finish_reason')}")


def status():
    if REMOTE:
        r = ready()
        return {"running": r, "ready": r, "remote": REMOTE, "endpoint": REMOTE, "profile": None,
                "busy": busy(), "held": False}
    f = foreign()
    if f:
        return {"running": True, "ready": ready(), "profile": f.get("profile"), "started_by": "hand", "pid": f["pid"],
                "experimental": bool(f.get("profile") and experimental(f["profile"])),
                "endpoint": f"http://127.0.0.1:{f.get('port', S['port'])}", "held": False, "busy": busy()}
    s = state()
    up = bool(s and alive(s["pid"]))
    idle = time.time() - float((STATE / "last_use").read_text()) if (STATE / "last_use").exists() else None
    return {"running": up, "ready": up and ready(), "profile": s and s["profile"],
            "experimental": bool(s and experimental(s["profile"])),
            "endpoint": f"http://127.0.0.1:{S['port']}" if up else None, "held": held(), "busy": up and busy(),
            "idle_s": idle and round(idle), "idle_stop_s": S["idle_s"]}


def check():
    """What the install looks like, without starting anything."""
    vor = HOME / "bin/vor" if HOME else None
    out = {"config": str(CONFIG), "home": str(HOME) if HOME else None,
           "engine": str(vor) if vor and vor.exists() else None,
           "model": S["model"] if S["model"] and Path(S["model"]).exists() else None,
           "profiles": sorted(profiles()) if HOME else [], "default_profile": S["profile"], "port": S["port"],
           "lock": S["lock"], "memory_max": S["memory_max"] or None,
           "remote": REMOTE or None}
    if vor and vor.exists():
        env = dict(os.environ, **({"LD_LIBRARY_PATH": S["ld_library_path"]} if S["ld_library_path"] else {}))
        r = subprocess.run([str(vor), "--version"], capture_output=True, text=True, env=env)
        out["engine_version"] = (r.stdout or r.stderr).strip()
    return out


def main():
    ap = argparse.ArgumentParser(prog="vor_local.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    q = sub.add_parser("ask")
    q.add_argument("prompt", nargs="?")
    q.add_argument("-f", "--file", action="append")
    q.add_argument("--max-new", type=int, default=4096)
    q.add_argument("--system")
    q.add_argument("--think", action="store_true", help="allow thinking (default off, as validated)")
    q.add_argument("--profile", help="a profile variant or id (default from the config)")
    q.add_argument("--raw", action="store_true", help="print the answer without the edit-header normalization")
    q.add_argument("--switch", action="store_true", help="allow stopping a different running profile")
    q.add_argument("--normalize", action="store_true", help="apply the edit-header normalizer on an experimental profile")
    st = sub.add_parser("start")
    st.add_argument("--profile", help="a profile variant or id (default from the config)")
    st.add_argument("--switch", action="store_true")
    st.add_argument("--hold-pid", type=int, help="keep the server up while this pid lives (VÖR Claude Launcher)")
    st.add_argument("--primary", action="store_true", help="primary-backend mode: thinking off unless a request asks")
    sp = sub.add_parser("stop")
    sp.add_argument("--force", action="store_true", help="stop even while a request runs")
    for c in ("status", "profiles", "check", "_watchdog"):
        sub.add_parser(c)
    a = ap.parse_args()
    STATE.mkdir(parents=True, exist_ok=True)
    if a.cmd == "ask":
        ask(a)
    elif a.cmd == "start":
        if REMOTE:
            if not ready():
                die(f"the remote server {REMOTE} is not reachable or not loaded")
            print(json.dumps({"running": True, "profile": S["profile"], "experimental": False,
                              "endpoint": REMOTE, "remote": True}))
            return
        variant = resolve(a.profile or S["profile"])
        ensure(variant, a.switch, a.primary)
        if a.hold_pid:
            (STATE / "hold").write_text(f"{a.hold_pid}\n")
        print(json.dumps({"running": True, "profile": variant, "experimental": experimental(variant),
                          "endpoint": base()}))
    elif a.cmd == "stop":
        if REMOTE:
            die("the server is remote; stop it on its own machine")
        s = state()
        if s and alive(s["pid"]) and busy() and not a.force:
            die("a request is running; retry later or use stop --force")
        (STATE / "hold").unlink(missing_ok=True)
        f = foreign()
        if f and not state():
            stop_foreign(f)
            print(json.dumps({"stopped": True, "started_by": "hand"}))
            return
        print(json.dumps({"stopped": bool(stop())}))
    elif a.cmd == "status":
        print(json.dumps(status()))
    elif a.cmd == "profiles":
        for v, p in profiles().items():
            print(f"{v:28s} {p.get('status', '?'):13s} GPU {p.get('rank_lists', {}).get('gpu', '?'):28s} "
                  f"RAM {p.get('rank_lists', {}).get('ram', '?')}")
    elif a.cmd == "check":
        print(json.dumps(check(), indent=1))
    else:
        watchdog()


if __name__ == "__main__":
    main()
