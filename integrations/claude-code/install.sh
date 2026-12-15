#!/usr/bin/env bash
# Install the VÖR skill (~/.claude/skills/vor), the VÖR Skill CLI (vor-skill), the VÖR Claude Launcher (vor-claude)
# and the VÖR MCP server, and write ~/.config/vor/local.json.
#   install.sh --model FILE.vor [--profile c14.1-ctx256k-res32k-vram16gb-ram32gb] [--port 8094] [--memory-max 27G]
#              [--lock PATH] [--ld-library-path DIR] [--bin-dir ~/.local/bin] [--force]
#   install.sh --remote URL [--api-key-file FILE] [--bin-dir ~/.local/bin] [--force]
#              [--no-skill] [--no-launcher] [--no-mcp]       (a local install adds the MCP tool only with --mcp)
# Nothing outside those places is changed. --force replaces an existing skill and settings file.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); HOME_DIR=$(cd "$HERE/../.." && pwd)
MODEL=""; PROFILE=c14.1-ctx256k-res32k-vram16gb-ram32gb; PORT=8094; MEM=27G; LOCK=""; LDP=""; BIN=$HOME/.local/bin; FORCE=0
REMOTE=""; KEYFILE=""; NO_SKILL=0; NO_LAUNCHER=0; NO_MCP=0; WANT_MCP=0
while (($#)); do
  case $1 in
    --model) MODEL=$(realpath "$2"); shift 2 ;;
    --profile) PROFILE=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --memory-max) MEM=$2; shift 2 ;;
    --lock) LOCK=$2; shift 2 ;;
    --ld-library-path) LDP=$2; shift 2 ;;
    --bin-dir) BIN=$2; shift 2 ;;
    --remote) REMOTE=$2; shift 2 ;;
    --api-key-file) KEYFILE=$2; shift 2 ;;
    --no-skill) NO_SKILL=1; shift ;;
    --no-launcher) NO_LAUNCHER=1; shift ;;
    --no-mcp) NO_MCP=1; shift ;;
    --mcp) WANT_MCP=1; shift ;;
    --force) FORCE=1; shift ;;
    *) echo "install.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
# the MCP tool cannot start a local server (the skill does that on demand): local installs get it only with --mcp
[[ -n $REMOTE || $WANT_MCP == 1 ]] || NO_MCP=1
# vor-claude runs through the skill's script, so without the skill there is no launcher either
if [[ $NO_SKILL == 1 && $NO_LAUNCHER != 1 ]]; then echo "note: --no-skill also leaves out vor-claude (it needs the skill)"; NO_LAUNCHER=1; fi
[[ -z $KEYFILE || -r $KEYFILE ]] || { echo "install.sh: cannot read --api-key-file $KEYFILE" >&2; exit 1; }
if [[ -n $REMOTE ]]; then
  [[ $REMOTE =~ ^https?:// ]] || { echo "install.sh: --remote URL must start with http:// or https://" >&2; exit 2; }
  REMOTE=${REMOTE%/}
else
  [[ -x $HOME_DIR/bin/vor ]] || { echo "install.sh: build VÖR first ($HOME_DIR/bin/vor is missing)" >&2; exit 1; }
  [[ -n $MODEL && -f $MODEL ]] || { echo "install.sh: --model FILE.vor is required" >&2; exit 1; }
  [[ -f $HOME_DIR/profiles/$PROFILE.json ]] || { echo "install.sh: no profile $PROFILE in $HOME_DIR/profiles" >&2; exit 1; }
fi
SK=$HOME/.claude/skills/vor; CFG=${XDG_CONFIG_HOME:-$HOME/.config}/vor/local.json
if [[ $NO_SKILL != 1 && -e $SK && $FORCE != 1 ]]; then echo "install.sh: $SK exists (use --force to replace it)" >&2; exit 1; fi
if [[ -e $CFG && $FORCE != 1 ]]; then echo "install.sh: $CFG exists (use --force to replace it)" >&2; exit 1; fi
mkdir -p "$BIN" "$(dirname "$CFG")"
if [[ $NO_SKILL != 1 ]]; then rm -rf "$SK"; mkdir -p "$SK/scripts"; cp "$HERE/skill/SKILL.md" "$SK/"; cp "$HERE/skill/scripts/"*.py "$SK/scripts/"; chmod +x "$SK/scripts/vor_local.py"; fi
if [[ $NO_LAUNCHER != 1 ]]; then ln -sf "$HERE/bin/vor-claude" "$BIN/vor-claude"; fi
if [[ $NO_SKILL != 1 ]]; then ln -sf "$HERE/bin/vor-skill" "$BIN/vor-skill"; fi
if [[ -n $REMOTE ]]; then
  umask 077
  python3 - "$CFG" "$HOME_DIR" "$REMOTE" "$KEYFILE" <<'PY'
import json, sys
cfg, home, remote, keyfile = sys.argv[1:]
s = {"home": home, "remote": remote}
if keyfile:
    s["api_key"] = open(keyfile).read().strip()
open(cfg, "w").write(json.dumps(s, indent=1) + "\n")
PY
  chmod 600 "$CFG"
else
  python3 - "$CFG" "$HOME_DIR" "$MODEL" "$PROFILE" "$PORT" "$MEM" "$LOCK" "$LDP" <<'PY'
import json, sys
cfg, home, model, profile, port, mem, lock, ldp = sys.argv[1:]
s = {"home": home, "model": model, "profile": profile, "port": int(port), "memory_max": mem}
if lock: s["lock"] = lock
if ldp: s["ld_library_path"] = ldp
open(cfg, "w").write(json.dumps(s, indent=1) + "\n")
PY
  chmod 600 "$CFG"
fi
# MCP server registration
MCP="$HOME_DIR/integrations/mcp/vor_mcp.py"; MCP_STATUS=""
if [[ $NO_MCP != 1 ]]; then
  if command -v claude &>/dev/null; then
    claude mcp remove --scope user vor >/dev/null 2>&1 || true
    if [[ -n $REMOTE ]]; then
      claude mcp add --scope user vor -- python3 "$MCP"
    else
      claude mcp add --scope user vor -e "VOR_URL=http://127.0.0.1:$PORT" -- python3 "$MCP"
    fi
    MCP_STATUS="mcp"
  else
    if [[ -n $REMOTE ]]; then
      echo "note: install 'claude' CLI, then run: claude mcp add --scope user vor -- python3 $MCP"
    else
      echo "note: install 'claude' CLI, then run: claude mcp add --scope user vor -e VOR_URL=http://127.0.0.1:$PORT -- python3 $MCP"
    fi
    MCP_STATUS="mcp-pending"
  fi
fi
# Report installed components
parts=()
[[ $NO_SKILL != 1 ]] && parts+=("skill $SK")
[[ $NO_LAUNCHER != 1 ]] && parts+=("command $BIN/vor-claude")
[[ $NO_SKILL != 1 ]] && parts+=("command $BIN/vor-skill")
[[ -n $MCP_STATUS ]] && parts+=("$MCP_STATUS")
parts+=("settings $CFG")
echo "installed: ${parts[*]}"
[[ $NO_SKILL == 1 ]] || case ":$PATH:" in *":$BIN:"*) ;; *) echo "note: add $BIN to PATH to use vor-skill and vor-claude" ;; esac
# Health check
if [[ -n $REMOTE ]]; then
  if [[ $NO_SKILL != 1 ]]; then
    "$SK/scripts/vor_local.py" status
  else
    if [[ -n $KEYFILE ]]; then   # the header comes from stdin: the key never shows in the process list
      curl -fsS --max-time 10 -H @- "$REMOTE/health" <<< "Authorization: Bearer $(tr -d '[:space:]' < "$KEYFILE")"
    else
      curl -fsS --max-time 10 "$REMOTE/health"
    fi
  fi
elif [[ $NO_SKILL != 1 ]]; then
  "$SK/scripts/vor_local.py" check
fi
