#!/usr/bin/env python3
"""MCP server over stdio for querying a VÖR server on the LAN.

Usage:
    # Add to Claude Code settings (mcpServers):
    #   claude mcp add --scope user vor -e VOR_URL=http://SERVER:8094 -e VOR_API_KEY_FILE=~/.config/vor/api-key \\
    #       -- python3 /path/to/vor_mcp.py
    #
    # Config (first found wins):
    #   URL:     env VOR_URL  →  'remote' in ~/.config/vor/local.json  →  http://127.0.0.1:8094
    #   API key: env VOR_API_KEY  →  file at env VOR_API_KEY_FILE  →  'api_key' in ~/.config/vor/local.json
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

def _vor_config_path() -> Path:
    return Path.home() / ".config" / "vor" / "local.json"


def _load_vor_config() -> dict:
    try:
        return json.loads(_vor_config_path().read_text())
    except Exception:
        return {}


def _resolve_url() -> str:
    env = os.environ.get("VOR_URL", "").strip()
    if env:
        return env.rstrip("/")
    cfg = _load_vor_config()
    remote = cfg.get("remote", "")
    if isinstance(remote, str) and remote.strip():
        return remote.strip().rstrip("/")
    return "http://127.0.0.1:8094"


def _resolve_api_key() -> str:
    env = os.environ.get("VOR_API_KEY", "").strip()
    if env:
        return env
    key_file = os.environ.get("VOR_API_KEY_FILE", "").strip()
    if key_file:
        try:
            return Path(key_file).read_text().strip()
        except Exception:
            pass
    cfg = _load_vor_config()
    key = cfg.get("api_key", "")
    if isinstance(key, str) and key.strip():
        return key.strip()
    return ""


VOR_URL: str = _resolve_url()
VOR_API_KEY: str = _resolve_api_key()

# ---------------------------------------------------------------------------
# HTTP helpers
# ---------------------------------------------------------------------------

def _http(path: str, body: dict | None = None, timeout: int = 10) -> dict:
    headers: dict[str, str] = {"Content-Type": "application/json"}
    if VOR_API_KEY:
        headers["Authorization"] = f"Bearer {VOR_API_KEY}"
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"{VOR_URL}{path}", data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as exc:
        raw = ""
        try:
            raw = exc.read().decode(errors="replace")[:300]
        except Exception:
            pass
        raise RuntimeError(f"HTTP {exc.code} from {path}: {raw}") from exc


# ---------------------------------------------------------------------------
# Tool implementations
# ---------------------------------------------------------------------------

def _tool_ask_vor(arguments: dict) -> list[dict]:
    prompt = arguments.get("prompt", "")
    system = arguments.get("system") or None
    files = arguments.get("files") or []
    max_tokens = int(arguments.get("max_tokens", 4096))
    max_tokens = max(1, min(32768, max_tokens))
    think = bool(arguments.get("think", False))

    # --- health check ---
    try:
        health = _http("/health", timeout=10)
    except Exception as exc:
        raise RuntimeError(f"the VÖR server {VOR_URL} is not reachable: {exc}") from exc
    if health.get("loaded") is not True or health.get("loading"):
        raise RuntimeError(f"the VÖR server {VOR_URL} is not loaded yet (still starting); try again shortly")

    max_context = int(health.get("max_context") or 262144)

    # --- build user message (file blocks + prompt) ---
    parts: list[str] = []
    for fpath in files:
        try:
            text = Path(fpath).read_text(errors="replace").rstrip()
        except Exception as exc:
            raise RuntimeError(f"cannot read file {fpath}: {exc}") from exc
        parts.append(f"=== FILE: {fpath} ===\n{text}\n")

    user_content = "\n".join(parts) + ("\n" if parts else "") + prompt

    # --- token count ---
    count_body: dict = {
        "messages": [{"role": "user", "content": user_content}],
    }
    if system:
        count_body["system"] = system
    count_resp = _http("/v1/messages/count_tokens", count_body, timeout=600)

    n_tokens = count_resp.get("input_tokens", 0)
    if n_tokens + max_tokens + 64 > max_context:
        raise RuntimeError(f"the prompt is {n_tokens:,} tokens; with max_tokens {max_tokens:,} "
                           f"it exceeds the {max_context:,}-token context (not truncated)")

    # --- chat completion ---
    messages: list[dict] = []
    if system:
        messages.append({"role": "system", "content": system})
    messages.append({"role": "user", "content": user_content})

    body: dict = {
        "messages": messages,
        "max_tokens": max_tokens,
        "temperature": 0,
        "stream": False,
        "reasoning_budget": -1 if think else 0,
    }

    t0 = time.time()
    resp = _http("/v1/chat/completions", body, timeout=7200)
    elapsed = time.time() - t0

    choice = resp["choices"][0]
    content = choice["message"].get("content") or ""
    finish = choice.get("finish_reason", "unknown")
    completion_tokens = resp.get("usage", {}).get("completion_tokens", 0)

    footer = f"[vör: {n_tokens} prompt tokens, {completion_tokens} tokens in {elapsed:.1f} s, finish {finish}]"
    return [{"type": "text", "text": content + "\n\n" + footer}]


def _tool_vor_status(_arguments: dict) -> list[dict]:
    result: dict = {"url": VOR_URL, "reachable": False}

    try:
        health = _http("/health", timeout=5)
        result["reachable"] = True
        result["loaded"] = health.get("loaded") is True and not health.get("loading")
        result["health"] = health
    except Exception:
        pass

    if result["reachable"]:
        try:
            result["slots"] = _http("/slots", timeout=5)
        except Exception:
            pass

    return [{"type": "text", "text": json.dumps(result, indent=2)}]


# ---------------------------------------------------------------------------
# Tool definitions
# ---------------------------------------------------------------------------

TOOLS: list[dict] = [
    {
        "name": "ask_vor",
        "description": (
            "Ask the local VÖR model (Qwen4-35B-A3B, exact weights) on the VÖR "
            "server. Use it for drafts, code, summaries and reviews that can run "
            "locally."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "prompt": {
                    "type": "string",
                    "description": "The user prompt to send to the model.",
                },
                "system": {
                    "type": "string",
                    "description": "Optional system message.",
                },
                "files": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": (
                        "File paths to read on this machine and prepend as "
                        "'=== FILE: path ===\\n<text>\\n' blocks before the prompt."
                    ),
                },
                "max_tokens": {
                    "type": "integer",
                    "description": "Maximum tokens to generate (1–32768).",
                    "default": 4096,
                },
                "think": {
                    "type": "boolean",
                    "description": "Enable reasoning (reasoning_budget -1).",
                    "default": False,
                },
            },
            "required": ["prompt"],
        },
    },
    {
        "name": "vor_status",
        "description": "Check VÖR server reachability and return health/slots info.",
        "inputSchema": {
            "type": "object",
            "properties": {},
        },
    },
]

_TOOL_DISPATCH = {
    "ask_vor": _tool_ask_vor,
    "vor_status": _tool_vor_status,
}

# ---------------------------------------------------------------------------
# JSON-RPC helpers
# ---------------------------------------------------------------------------

def _log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def _send(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def _result(id_: object, result: object) -> dict:
    return {"jsonrpc": "2.0", "id": id_, "result": result}


def _error(id_: object, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": id_, "error": {"code": code, "message": message}}


# ---------------------------------------------------------------------------
# Request dispatch
# ---------------------------------------------------------------------------

def _handle(msg: dict) -> dict | None:
    method = msg.get("method", "")
    id_ = msg.get("id")
    params = msg.get("params") or {}

    # --- notifications (no id → no reply) ---
    if id_ is None:
        return None

    # --- initialize ---
    if method == "initialize":
        client_version = params.get("protocolVersion")
        version = client_version if isinstance(client_version, str) else "2025-06-18"
        return _result(id_, {
            "protocolVersion": version,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "vor", "version": "0.1.0"},
        })

    # --- ping ---
    if method == "ping":
        return _result(id_, {})

    # --- tools/list ---
    if method == "tools/list":
        return _result(id_, {"tools": TOOLS})

    # --- tools/call ---
    if method == "tools/call":
        tool_name = params.get("name", "")
        arguments = params.get("arguments") or {}
        fn = _TOOL_DISPATCH.get(tool_name)
        if fn is None:
            return _result(id_, {
                "content": [{"type": "text", "text": f"Unknown tool: {tool_name}"}],
                "isError": True,
            })
        try:
            content = fn(arguments)
            return _result(id_, {"content": content})
        except Exception as exc:
            return _result(id_, {
                "content": [{"type": "text", "text": str(exc)}],
                "isError": True,
            })

    # --- unknown method ---
    return _error(id_, -32601, f"Method not found: {method}")


# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------

def main() -> None:
    _log(f"vor MCP server starting (url={VOR_URL})")
    for raw_line in sys.stdin:
        raw_line = raw_line.strip()
        if not raw_line:
            continue
        try:
            msg = json.loads(raw_line)
        except json.JSONDecodeError:
            _send(_error(None, -32700, "Parse error"))
            continue
        try:
            reply = _handle(msg)
        except Exception as exc:
            _log(f"Internal error: {exc}")
            reply = _error(msg.get("id"), -32603, f"Internal error: {exc}")
        if reply is not None:
            _send(reply)


if __name__ == "__main__":
    main()
