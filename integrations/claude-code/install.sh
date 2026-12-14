#!/usr/bin/env bash
# Install the VÖR skill (~/.claude/skills/vor), the VÖR Skill CLI (vor-skill) and the VÖR Claude Launcher (vor-claude)
# for this user, and write ~/.config/vor/local.json.
#   install.sh --model FILE.vor [--profile c14-vram16gb-ram32gb] [--port 8094] [--memory-max 27G]
#              [--lock PATH] [--ld-library-path DIR] [--bin-dir ~/.local/bin] [--force]
# Nothing outside those three places is changed. --force replaces an existing skill and settings file.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); HOME_DIR=$(cd "$HERE/../.." && pwd)
MODEL=""; PROFILE=c14-vram16gb-ram32gb; PORT=8094; MEM=27G; LOCK=""; LDP=""; BIN=$HOME/.local/bin; FORCE=0
while (($#)); do
  case $1 in
    --model) MODEL=$(realpath "$2"); shift 2 ;;
    --profile) PROFILE=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --memory-max) MEM=$2; shift 2 ;;
    --lock) LOCK=$2; shift 2 ;;
    --ld-library-path) LDP=$2; shift 2 ;;
    --bin-dir) BIN=$2; shift 2 ;;
    --force) FORCE=1; shift ;;
    *) echo "install.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
[[ -x $HOME_DIR/bin/vor ]] || { echo "install.sh: build VÖR first ($HOME_DIR/bin/vor is missing)" >&2; exit 1; }
[[ -n $MODEL && -f $MODEL ]] || { echo "install.sh: --model FILE.vor is required" >&2; exit 1; }
[[ -f $HOME_DIR/profiles/$PROFILE.json ]] || { echo "install.sh: no profile $PROFILE in $HOME_DIR/profiles" >&2; exit 1; }
SK=$HOME/.claude/skills/vor; CFG=${XDG_CONFIG_HOME:-$HOME/.config}/vor/local.json
if [[ -e $SK && $FORCE != 1 ]]; then echo "install.sh: $SK exists (use --force to replace it)" >&2; exit 1; fi
if [[ -e $CFG && $FORCE != 1 ]]; then echo "install.sh: $CFG exists (use --force to replace it)" >&2; exit 1; fi
rm -rf "$SK"; mkdir -p "$SK/scripts" "$BIN" "$(dirname "$CFG")"
cp "$HERE/skill/SKILL.md" "$SK/"; cp "$HERE/skill/scripts/"*.py "$SK/scripts/"; chmod +x "$SK/scripts/vor_local.py"
ln -sf "$HERE/bin/vor-skill" "$BIN/vor-skill"; ln -sf "$HERE/bin/vor-claude" "$BIN/vor-claude"
python3 - "$CFG" "$HOME_DIR" "$MODEL" "$PROFILE" "$PORT" "$MEM" "$LOCK" "$LDP" <<'PY'
import json, sys
cfg, home, model, profile, port, mem, lock, ldp = sys.argv[1:]
s = {"home": home, "model": model, "profile": profile, "port": int(port), "memory_max": mem}
if lock: s["lock"] = lock
if ldp: s["ld_library_path"] = ldp
open(cfg, "w").write(json.dumps(s, indent=1) + "\n")
PY
echo "installed: skill $SK, commands $BIN/vor-skill and $BIN/vor-claude, settings $CFG"
case ":$PATH:" in *":$BIN:"*) ;; *) echo "note: add $BIN to PATH to use vor-skill and vor-claude" ;; esac
"$SK/scripts/vor_local.py" check
