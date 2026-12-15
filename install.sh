#!/usr/bin/env bash
# VÖR installer: Linux x86-64 and Linux inside WSL2, NVIDIA RTX 40 series.
#
#   curl -fsSL https://raw.githubusercontent.com/Daanish-Alif/vor/main/install.sh | bash
#
# Checks the machine, asks a few questions, one at a time, then installs everything into one folder (default
# ~/.local/share/vor) and one command (~/.local/bin/vor). Nothing is installed system-wide; if system packages are
# missing (curl, python3-venv, ...) it lists them and runs `sudo apt install` only if you say yes. Options:
#
#   --yes                 take the default answer to every question
#   --dir DIR             install folder                       --models-dir DIR   where the model file goes
#   --version TAG         release to install (default: newest)  --source           build from source instead
#   --archive FILE        install this release archive (a local file) instead of downloading one
#   --gguf-dir DIR        use GGUF files already on disk        --vor-file FILE    use a converted .vor already on disk
#   --profile ID          launch profile (default: a tuned profile made for this machine's GPU and RAM, else C14.1 with
#                         its memory settings computed for this machine)
#   --skill | --no-skill  install the Claude Code skill or not  --keep-gguf        keep the GGUF files after converting
#   --no-test             skip the test question at the end
#   --client URL          client only: pair with the VÖR server at URL (https://, on its Settings page) and install
#                         the VÖR link, skill, MCP tool and vor-claude (no GPU, no model download)
#   --code CODE           the pairing code (server: Settings → Devices and apps → Add a device)
#   --link-port PORT      client only: the local link's port (default 18094)
#   --no-mcp | --no-launcher   client only: leave out the MCP tool or vor-claude
#
# Run it again to upgrade (or `vor update`): it keeps the model, settings and paired devices.
set -euo pipefail

REPO=Daanish-Alif/vor
PORT=8094

main() {
  setup_terminal
  trap 'printf "\n%sError:%s the installer stopped unexpectedly (install.sh line %s). Run it again; it continues where it stopped.\n" "$E" "$R" "$LINENO" >&2' ERR
  parse_args "$@"
  banner
  choose_mode
  if [[ $MODE == client ]]; then client_install; finish_client; return; fi
  preflight
  questions
  summary
  install_engine
  install_runtime
  install_model
  write_config
  [[ $SKILL == yes ]] && install_skill
  [[ $TEST == yes ]] && test_question
  finish
}

# ---------------------------------------------------------------------------------------------------------------- ui
setup_terminal() {
  if [[ -t 1 ]]; then B=$'\e[1m'; D=$'\e[2m'; R=$'\e[0m'; C=$'\e[36m'; G=$'\e[32m'; Y=$'\e[33m'; E=$'\e[31m'
  else B= D= R= C= G= Y= E=; fi
}
say()  { printf '%s\n' "$*"; }
TAGLINE="Computation optimized for maximum fidelity."
step() { printf '\n%s==>%s %s%s%s\n' "$C" "$R" "$B" "$*" "$R"; }
ok()   { printf '  %s✓%s %s\n' "$G" "$R" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$R" "$*"; }
die()  { printf '\n%sError:%s %s\n' "$E" "$R" "$*" >&2; exit 1; }
gb()   { awk -v b="$1" 'BEGIN { printf "%.1f GB", b / 1e9 }'; }

# ---------------------------------------------------------------------------------------------------------- progress
# Only the steps that take minutes show progress. On a terminal the line updates in place; when the output goes to a
# file or a pipe (tee, script), a line every 30 seconds, so a log still shows the install moving.
BG=
trap '[[ -n $BG ]] && kill "$BG" 2>/dev/null; printf "\n"; exit 130' INT
hms() { local s=$1; ((s >= 3600)) && printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60)) || printf '%dm%02ds' $((s / 60)) $((s % 60)); }
size_of() { stat -c %s "$1" 2>/dev/null || echo 0; }
partial_size() {   # FILE: the converter writes .FILE.<id>.partial beside FILE and renames it at the end
  local f; for f in "$(dirname "$1")/.$(basename "$1")".*.partial; do [[ -f $f ]] && { size_of "$f"; return; }; done; size_of "$1"
}
read_pos() {   # pid file -> how far the process has read the file (its open file's offset)
  local fd; for fd in /proc/$1/fd/*; do
    [[ $(readlink "$fd" 2>/dev/null) == "$2" ]] && { awk '/^pos:/ { print $2 }' "/proc/$1/fdinfo/${fd##*/}" 2>/dev/null; return; }
  done; echo 0
}
# progress PID LABEL TOTAL_BYTES MEASURE...   waits for PID; MEASURE prints the bytes done (TOTAL 0: elapsed time only)
progress() {
  local pid=$1 label=$2 total=$3; shift 3
  local t0=$SECONDS start= last=-30 line tty=0; [[ -t 1 ]] && tty=1
  BG=$pid
  while kill -0 "$pid" 2>/dev/null; do
    local el=$((SECONDS - t0))
    if ((total > 0)); then
      local got; got=$("$@" 2>/dev/null); got=${got:-0}; [[ -z $start ]] && start=$got
      line=$(awk -v d="$got" -v t="$total" -v s="$start" -v e="$el" 'BEGIN {
        p = d / t * 100; if (p > 99.9) p = 99.9; r = e > 2 ? (d - s) / e : 0
        printf "%5.1f%%  %.1f of %.1f GB", p, d / 1e9, t / 1e9
        if (r > 0) { left = (t - d) / r; printf "  %.0f MB/s  about %s left", r / 1e6,
          (left >= 3600 ? sprintf("%dh%02dm", left / 3600, (left % 3600) / 60) : sprintf("%d min", left / 60 + 1)) } }')
    else line="$(hms "$el")"; fi
    if ((tty)); then printf '\r\e[K  %s  %s' "$label" "$line"
    elif ((el - last >= 30)); then printf '  %s  %s\n' "$label" "$line"; last=$el; fi
    sleep 1
  done
  ((tty)) && printf '\r\e[K'
  BG=
  wait "$pid"
}

# Questions read the keyboard even when this script arrives through a pipe (curl ... | bash).
TTY=
open_tty() {
  [[ -n $TTY ]] && return
  if [[ -t 0 ]]; then TTY=/dev/stdin
  elif { : < /dev/tty; } 2>/dev/null; then TTY=/dev/tty
  else die "no terminal to ask questions on; run with --yes (and the options you need)"; fi
}
QN=0
# choose "question" default_index "option 1" "option 2" ...   -> sets CHOICE (1-based)
choose() {
  local q=$1 def=$2; shift 2
  if (($# == 1)); then   # nothing to choose: "Which model?" shows as "Model: ..."
    local l=${q%%\?*}; l=${l#Which }; CHOICE=1; printf '\n%s%s:%s %s\n' "$B" "${l^}" "$R" "$1"; return
  fi
  QN=$((QN + 1))
  if [[ $YES == 1 ]]; then CHOICE=$def; return; fi
  open_tty
  printf '\n%s%s. %s%s\n' "$B" "$QN" "$q" "$R"
  local i=1; for o in "$@"; do printf '   %s%d)%s %s\n' "$C" "$i" "$R" "$o"; i=$((i + 1)); done
  while true; do
    printf '   Choose 1-%d [%d]: ' "$#" "$def"; local a; read -r a < "$TTY" || a=
    a=${a:-$def}
    if [[ $a =~ ^[0-9]+$ ]] && ((a >= 1 && a <= $#)); then CHOICE=$a; return; fi
    printf '   %sPlease type a number from 1 to %d.%s\n' "$Y" "$#" "$R"
  done
}
# ask_path "question" default -> sets ANSWER
ask_path() {
  local q=$1 def=$2
  QN=$((QN + 1))
  if [[ $YES == 1 ]]; then ANSWER=$def; return; fi
  open_tty
  printf '\n%s%s. %s%s\n   [%s]: ' "$B" "$QN" "$q" "$R" "$def"; local a; read -r a < "$TTY" || a=
  a=${a:-$def}; ANSWER=${a/#\~/$HOME}
}

# ----------------------------------------------------------------------------------------------------------- options
parse_args() {
  YES=0; DIR=; MODELS=; VERSION=; SOURCE=; ARCHIVE=; GGUF_DIR=; VOR_FILE=; PROFILE=; SKILL=; KEEP_GGUF=; TEST=yes
  MODE=; CLIENT=; PAIR_CODE=; NO_MCP=; NO_LAUNCHER=; LINK_PORT=18094; CLIENT_UPDATE=
  while (($#)); do
    case $1 in
      --yes|-y) YES=1; shift ;;
      --dir) DIR=$2; shift 2 ;;
      --models-dir) MODELS=$2; shift 2 ;;
      --version) VERSION=$2; shift 2 ;;
      --source) SOURCE=yes; shift ;;
      --archive) ARCHIVE=$(realpath "$2"); shift 2 ;;
      --gguf-dir) GGUF_DIR=$(realpath "$2"); shift 2 ;;
      --vor-file) VOR_FILE=$(realpath "$2"); shift 2 ;;
      --profile) PROFILE=$2; shift 2 ;;
      --skill) SKILL=yes; shift ;;
      --no-skill) SKILL=no; shift ;;
      --keep-gguf) KEEP_GGUF=yes; shift ;;
      --no-test) TEST=no; shift ;;
      --client) CLIENT=${2%/}; MODE=client; [[ $CLIENT =~ ^https:// ]] || die "--client: the address starts with https:// (see the server's Settings page)"; shift 2 ;;
      --code) PAIR_CODE=$2; shift 2 ;;
      --link-port) LINK_PORT=$2; shift 2 ;;
      --client-update) MODE=client; CLIENT_UPDATE=yes; shift ;;   # vor update on a client: keep the pairing
      --no-mcp) NO_MCP=yes; shift ;;
      --no-launcher) NO_LAUNCHER=yes; shift ;;
      -h|--help) sed -n '2,24p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) die "unknown option $1 (see --help)" ;;
    esac
  done
}

banner() {
  printf '\n%sVÖR%s  %s\n' "$B" "$R" "$TAGLINE"
  say "${D}This installs VÖR for your user: the inference engine and client, or the client only.$R"
}

# --------------------------------------------------------------------------------------------------------- preflight
preflight() {
  step "Checking this machine"
  [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die "VÖR needs Linux on x86-64 (or WSL2 on Windows)."
  WSL=no; grep -qi microsoft /proc/version 2>/dev/null && WSL=yes
  ok "Linux $(uname -r | cut -d- -f1)$([[ $WSL == yes ]] && echo ', inside WSL2')"

  need_packages curl:curl tar:tar gzip:gzip sha256sum:coreutils awk:gawk python3:python3 openssl:openssl @venv:python3-venv

  command -v nvidia-smi >/dev/null || die "no NVIDIA driver found (nvidia-smi is missing).$([[ $WSL == yes ]] &&
    echo ' In WSL2, install the NVIDIA driver on Windows; never inside WSL.')"
  local gpu; gpu=$(nvidia-smi --query-gpu=name,memory.total,compute_cap,driver_version --format=csv,noheader,nounits | sed -n 1p)
  IFS=, read -r GPU_NAME VRAM_MIB CC DRIVER <<< "$gpu"
  GPU_NAME=$(echo $GPU_NAME); VRAM_MIB=${VRAM_MIB// /}; CC=${CC// /}; DRIVER=${DRIVER// /}
  VRAM_GB=$(( (VRAM_MIB + 512) / 1024 )); VRAM_GB=${VOR_TEST_VRAM_GB:-$VRAM_GB}   # (the test variables imitate another machine)
  [[ $CC == 8.9 ]] || die "$GPU_NAME is not supported yet: VÖR alpha runs on RTX 40 series (Ada) GPUs only."
  (( ${DRIVER%%.*} >= 580 )) || die "NVIDIA driver $DRIVER is too old: VÖR needs the R580 driver or newer."
  ((VRAM_GB >= 8)) || die "$GPU_NAME has $VRAM_GB GB of VRAM: VÖR needs 8 GB or more."
  ok "$GPU_NAME, $VRAM_GB GB VRAM, driver $DRIVER"

  RAM_GIB=$(awk '/MemTotal/ { printf "%.1f", $2 / 1048576 }' /proc/meminfo); RAM_GIB=${VOR_TEST_RAM_GIB:-$RAM_GIB}
  ok "$RAM_GIB GiB RAM"
  if awk -v r="$RAM_GIB" 'BEGIN { exit !(r < 28) }'; then   # less RAM works: more of the model streams from the SSD
    warn "less than 32 GB of RAM: VÖR runs, but more of the model is read from the SSD while it answers, so it is slower.$(
      [[ $WSL == yes ]] && echo " WSL2 gives Linux half of the Windows RAM by default; you can raise it in %UserProfile%\.wslconfig ([wsl2] memory=...), then run 'wsl --shutdown' and this installer again.")"
  fi

  GLIBC=$(getconf GNU_LIBC_VERSION | awk '{print $2}')
  python3 -c 'import sys; sys.exit(sys.version_info < (3, 12))' ||
    die "VÖR needs Python 3.12 or newer (this system has $(python3 -c 'import platform; print(platform.python_version())')). Ubuntu 24.04 and newer have it."
  ok "Python $(python3 -c 'import platform; print(platform.python_version())'), glibc $GLIBC"
}

# need_packages CMD:PACKAGE ...   (@venv: Python's venv module) -> every missing one in one list; offers `sudo apt install`
need_packages() {
  local missing=() pair
  for pair in "$@"; do
    local cmd=${pair%%:*} pkg=${pair#*:}
    if [[ $cmd == @venv ]]; then command -v python3 >/dev/null && ! python3 -c 'import venv, ensurepip' 2>/dev/null && missing+=("$pkg")
    else command -v "$cmd" >/dev/null || missing+=("$pkg"); fi
  done
  ((${#missing[@]})) || return 0
  local cmd="sudo apt install -y ${missing[*]}"
  warn "missing system packages: ${missing[*]}"
  if ! command -v apt-get >/dev/null; then die "install them with your system's package manager, then run this installer again."; fi
  if [[ $YES == 1 ]]; then die "install them with: $cmd   then run this installer again."; fi
  choose "Install them now? This runs: $cmd (it asks for your password)" 1 "Yes, install them" "No, I will do it myself"
  [[ $CHOICE == 1 ]] || die "install them with: $cmd   then run this installer again."
  open_tty
  sudo apt-get update -qq < "$TTY" && sudo apt-get install -y "${missing[@]}" < "$TTY" || die "the package install failed; run it yourself: $cmd"
  ok "installed ${missing[*]}"
}

glibc_ok() { python3 -c "import sys; a, b = '$GLIBC'.split('.')[:2]; sys.exit((int(a), int(b)) < (2, 38))"; }

# --------------------------------------------------------------------------------------------------------- questions
questions() {
  step "A few questions (press Enter for the default)"

  ask_path "Where should VÖR be installed?" "${DIR:-$HOME/.local/share/vor}"
  DIR=$ANSWER; mkdir -p "$DIR"; DIR=$(cd "$DIR" && pwd)

  # engine: a release, or the source
  if [[ -n $ARCHIVE ]]; then ENGINE=archive
  elif [[ $SOURCE == yes ]]; then ENGINE=source
  else
    local rec=1; glibc_ok || rec=2
    choose "How do you want the engine?" $rec \
      "Download the prebuilt release (about 60 MB, recommended)$(glibc_ok || echo "; needs glibc 2.38+, you have $GLIBC")" \
      "Build it from source (needs git and Podman or Docker, or GCC 13+, CMake and Ninja; a few minutes)"
    ENGINE=$([[ $CHOICE == 1 ]] && echo release || echo source)
  fi
  [[ $ENGINE == source ]] || glibc_ok || die "the prebuilt engine needs glibc 2.38 or newer (you have $GLIBC); use --source"
  fetch_engine_source            # small and quick: gives the catalog and the profiles before the big downloads

  # model (one in the catalog today)
  local cat=$ROOT/models/catalog.json n
  n=$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))['models']))" "$cat")
  mapfile -t names < <(python3 -c "import json,sys
for m in json.load(open(sys.argv[1]))['models']: print(f\"{m['name']} — {m['summary']}\")" "$cat")
  choose "Which model?" 1 "${names[@]}"
  MODEL_INDEX=$((CHOICE - 1))
  eval "$(python3 - "$cat" "$MODEL_INDEX" <<'PY'
import json, shlex, sys
m = json.load(open(sys.argv[1]))["models"][int(sys.argv[2])]
s = m["source"]
for k, v in {"MODEL_ID": m["id"], "MODEL_NAME": m["name"], "MODEL_FILE": m["file"], "MODEL_SIZE": m["size"],
             "MODEL_SHA": m["sha256"], "SRC_REPO": s["repo"], "SRC_REV": s["revision"],
             "SRC_SIZE": sum(f["size"] for f in s["files"]), "CONVERT_RAM": m["convert_ram_gb"]}.items():
    print(f"{k}={shlex.quote(str(v))}")
print("SRC_PATHS=(" + " ".join(shlex.quote(f["path"]) for f in s["files"]) + ")")
print("SRC_SIZES=(" + " ".join(str(f["size"]) for f in s["files"]) + ")")
print("SRC_SHAS=(" + " ".join(f["sha256"] for f in s["files"]) + ")")
print("CONVERT_ARGS=(" + " ".join(shlex.quote(a) for a in m["convert"]) + ")")
print("PROFILE_IDS=(" + " ".join(shlex.quote(p["id"]) for p in m["profiles"]) + ")")
print("PROFILE_LABELS=(" + " ".join(shlex.quote(p["label"]) for p in m["profiles"]) + ")")
print("PROFILE_VRAM=(" + " ".join(str(p["vram_gb"]) for p in m["profiles"]) + ")")
print("PROFILE_RAM=(" + " ".join(str(p["ram_gb"]) for p in m["profiles"]) + ")")
PY
)"

  choose_profile                 # right after the model: what this machine gets, before the storage questions

  # where the model comes from
  if [[ -z $VOR_FILE && -z $GGUF_DIR && -f $DIR/config.json ]]; then
    local _cfg_model; _cfg_model=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['models'][0]['model'])" "$DIR/config.json" 2>/dev/null) || _cfg_model=
    if [[ -n $_cfg_model && -f $_cfg_model && $(basename "$_cfg_model") == "$MODEL_FILE" ]]; then
      VOR_FILE=$_cfg_model
      ok "model: $VOR_FILE (kept from your settings)"
    fi
  fi
  if [[ -n $VOR_FILE ]]; then MODEL_FROM=vor
  elif [[ -n $GGUF_DIR ]]; then MODEL_FROM=gguf
  else
    choose "Where should the model come from?" 1 \
      "Download it from Hugging Face ($(gb "$SRC_SIZE"), then converted on this machine)" \
      "I already have the GGUF files on this machine" \
      "I already have the converted .vor file"
    case $CHOICE in
      1) MODEL_FROM=download ;;
      2) MODEL_FROM=gguf; ask_path "Folder with the GGUF files?" "$HOME"; GGUF_DIR=$(realpath "$ANSWER") ;;
      3) MODEL_FROM=vor
         while true; do
           ask_path "Path of the .vor file?" "$DIR/models/$MODEL_FILE"
           VOR_FILE=$(realpath -m "$ANSWER")
           [[ -f $VOR_FILE ]] && break
           if [[ $YES == 1 ]]; then die "$VOR_FILE not found"; fi
           say "   Not found: $VOR_FILE"
         done ;;
    esac
  fi
  if [[ $MODEL_FROM == vor ]]; then
    [[ -f $VOR_FILE ]] || die "$VOR_FILE not found"
    MODELS=$(dirname "$VOR_FILE"); PACK=$VOR_FILE
  else
    ask_path "Where should the model file go? (needs fast local storage, ideally an NVMe SSD)" "${MODELS:-$DIR/models}"
    MODELS=$ANSWER; mkdir -p "$MODELS"; MODELS=$(cd "$MODELS" && pwd); PACK=$MODELS/$MODEL_FILE
    [[ $WSL == yes && $MODELS == /mnt/* ]] && warn "$MODELS is on the Windows drive: loading through /mnt is many times slower. A folder in your Linux home is better."
    if [[ $MODEL_FROM == gguf ]]; then
      for p in "${SRC_PATHS[@]}"; do [[ -f $GGUF_DIR/$(basename "$p") ]] || die "$GGUF_DIR has no $(basename "$p")"; done
    fi
    local need=$MODEL_SIZE; [[ $MODEL_FROM == download ]] && need=$((MODEL_SIZE + SRC_SIZE))
    [[ -f $PACK ]] && need=0
    local free; free=$(df -B1 --output=avail "$MODELS" | tail -1)
    ((free > need + 2000000000)) || die "$MODELS has $(gb "$free") free; the model needs $(gb "$need")"
    if [[ $MODEL_FROM == download && -z $KEEP_GGUF ]]; then
      choose "Delete the downloaded GGUF files after the conversion? (frees $(gb "$SRC_SIZE"))" 1 "Yes" "No, keep them"
      KEEP_GGUF=$([[ $CHOICE == 2 ]] && echo yes || echo no)
    fi
  fi

  # Claude Code skill
  if [[ -z $SKILL ]]; then
    if command -v claude >/dev/null; then
      choose "Install the VÖR skill for Claude Code? (Claude Code can then ask the local model)" 1 "Yes" "No"
      SKILL=$([[ $CHOICE == 1 ]] && echo yes || echo no)
    else SKILL=no; fi
  fi
}

# Launch profile (owner decision D28): a machine with the GPU and RAM a tuned profile was made for gets that profile
# (C14.1 first); any other machine gets C14.1 with its memory settings computed at each start ("c14.1-ctx256k-res32k-auto-vram<V>gb-ram<R>gb").
choose_profile() {
  # the name says what it is to every user: C14.1, fitted by the installer (not tuned), for this VRAM and RAM
  AUTO_PROFILE="c14.1-ctx256k-res32k-auto-vram${VRAM_GB}gb-ram$(printf '%.0f' "$RAM_GIB")gb"
  if [[ $PROFILE == c14-this-machine || $PROFILE == c14-auto-* || $PROFILE == c14.1-ctx256k-res32k-auto-* ]]; then   # computed at install, so not in the release's profiles/
    PROFILE=$AUTO_PROFILE
    MACHINE_PROFILE=yes; PROFILE_FROM_FLAG=yes; PROFILE_WHY="C14.1 with memory settings computed for $VRAM_GB GB VRAM and $RAM_GIB GiB RAM"
    return
  elif [[ -n $PROFILE ]]; then
    [[ -f $ROOT/profiles/$PROFILE.json ]] || die "no profile $PROFILE (installed: $(ls "$ROOT/profiles" | sed 's/\.json$//' | tr '\n' ' '))"
    PROFILE_WHY="chosen with --profile"; PROFILE_FROM_FLAG=yes; return
  fi
  local had; had=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['engine']['profile'])" "$DIR/config.json" 2>/dev/null) || had=
  case $had in   # profiles renamed when the conversation cache became standard (C4.2, C6.1, C14.1; C17 replaces the 8 GB starter)
    c4.1-vram16gb-ram32gb) had=c4.2-ctx256k-res32k-vram16gb-ram32gb ;; c6-vram16gb-ram32gb) had=c6.1-ctx256k-res32k-vram16gb-ram32gb ;;
    c14-vram16gb-ram32gb) had=c14.1-ctx256k-res32k-vram16gb-ram32gb ;; c4.1-vram8gb-ram64gb) had=c17-ctx256k-res24k-vram8gb-ram64gb ;;
  esac
  if [[ $had == c14-this-machine || $had == c14-auto-* || $had == c14.1-ctx256k-res32k-auto-* ]]; then   # an upgrade: the new version folder gets the file again
    PROFILE=$AUTO_PROFILE; MACHINE_PROFILE=yes; PROFILE_WHY="kept from your settings; recomputed for $VRAM_GB GB VRAM and $RAM_GIB GiB RAM"
    say ""; ok "launch profile: $PROFILE ($PROFILE_WHY)"; return
  elif [[ -n $had && -f $ROOT/profiles/$had.json ]]; then
    PROFILE=$had; MACHINE_PROFILE=no; PROFILE_WHY="kept from your settings; vor profiles use NAME changes it"
    say ""; ok "launch profile: $PROFILE ($PROFILE_WHY)"; return
  fi
  local tuned=() i
  for i in "${!PROFILE_IDS[@]}"; do
    local st; st=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('status',''))" "$ROOT/profiles/${PROFILE_IDS[i]}.json" 2>/dev/null) || st=
    [[ $st == untuned || -z $st ]] && continue
    ((VRAM_GB == PROFILE_VRAM[i])) && awk -v r="$RAM_GIB" -v n="${PROFILE_RAM[i]}" 'BEGIN { exit !(r >= n * 0.85 && r <= n * 1.05) }' &&
      tuned+=("$i")
  done
  if ((${#tuned[@]})); then
    say ""; ok "this machine matches the tuned profiles for $VRAM_GB GB VRAM and ${PROFILE_RAM[${tuned[0]}]} GB RAM"
    local labels=(); for i in "${tuned[@]}"; do labels+=("${PROFILE_LABELS[i]}"); done
    choose "Which launch profile? (all use the exact weights; they differ in speed and in how they share GPU, RAM and SSD)" 1 "${labels[@]}"
    PROFILE=${PROFILE_IDS[${tuned[$((CHOICE - 1))]}]}; PROFILE_WHY="tuned for this GPU and RAM"; MACHINE_PROFILE=no
  else
    PROFILE=$AUTO_PROFILE; MACHINE_PROFILE=yes
    PROFILE_WHY="C14.1 with memory settings computed for $VRAM_GB GB VRAM and $RAM_GIB GiB RAM"
    say ""; ok "launch profile: $PROFILE_WHY (no tuned profile is made for this machine yet)"
  fi
}

# $AUTO_PROFILE.json: C14.1's ranking and exact math; the RAM budget is left to the engine, which plans it at each start
# from the memory free then, keeping 1 GB for the system.
write_machine_profile() {
  local base; base=$(ls "$ROOT"/profiles/c14.1-ctx*-res*-vram*.json 2>/dev/null | sed -n 1p)
  [[ -n $base ]] || die "the release has no C14.1 profile to start from"
  python3 - "$base" "$ROOT/profiles/$AUTO_PROFILE.json" "$VRAM_GB" "$RAM_GIB" "$GPU_NAME" "$AUTO_PROFILE" <<'PY'
import json, sys
base, out, vram, ram, gpu, auto = sys.argv[1:]
p = json.load(open(base))
p["variant"], p["status"] = auto, "auto"
p["note"] = (f"C14.1 for this machine ({gpu}, {vram} GB VRAM, {ram} GiB RAM), written by install.sh: C14.1's expert ranking "
             "and exact math, the RAM budget planned by the engine at each start. Not tuned on this machine.")
p["hardware"] = {"vram_gb": int(vram), "ram_gib": float(ram), "reference": "this machine (computed, not tuned)"}
p["engine"].pop("resident-budget-gib", None)
p["engine"]["ram-reserve-mib"] = 1024
p.pop("fingerprint", None)
json.dump(p, open(out, "w"), indent=1)
PY
  ok "profile $AUTO_PROFILE written ($ROOT/profiles/$AUTO_PROFILE.json)"
}

choose_mode() {
  if [[ -n $MODE ]]; then return; fi
  if [[ $YES == 1 ]]; then MODE=full; return; fi
  choose "What do you want to install?" 1 \
    "Inference engine + client: the VÖR engine, model and server on this machine (NVIDIA RTX 40 series GPU), plus the Claude Code tools" \
    "Client only: the Claude Code tools (VÖR skill, VÖR MCP tool, vor-claude) for a VÖR server on your network (no GPU, no model download)"
  MODE=$([[ $CHOICE == 1 ]] && echo full || echo client)
}

client_install() {
  step "Checking this machine"
  local missing=()
  command -v python3 >/dev/null || missing+=(python3)
  command -v curl    >/dev/null || missing+=(curl)
  command -v tar     >/dev/null || missing+=(tar)
  ((${#missing[@]} == 0)) || die "missing: ${missing[*]}; install them and run the installer again"
  ok "python3, curl, tar"

  step "Claude Code"
  if command -v claude >/dev/null; then
    ok "found: $(claude --version 2>/dev/null | head -1)"
  else
    choose "Claude Code is not installed. Install it now (Anthropic's official installer)?" 1 "Yes" "No: install only the VÖR files; add the MCP tool later"
    if [[ $CHOICE == 1 ]]; then
      curl -fsSL https://claude.ai/install.sh | bash || die "the Claude Code installer failed; install it from https://claude.com/claude-code and run this again"
      export PATH="$HOME/.local/bin:$PATH"
      command -v claude >/dev/null || die "Claude Code was installed but 'claude' is not on PATH; open a new terminal and run this again"
      ok "Claude Code installed: log in by running 'claude' once"
    else
      warn "without Claude Code the MCP tool is not registered; run this installer again after installing it"
    fi
  fi

  step "Getting the client files"
  local src_dir
  DIR=${DIR:-$HOME/.local/share/vor}
  if [[ -f ${BASH_SOURCE[0]:-} && -f "$(dirname "${BASH_SOURCE[0]}")/integrations/claude-code/install.sh" ]]; then
    src_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  else
    release_info
    local tmp; tmp=$(mktemp -d)
    say "  downloading the VÖR $TAG integration files..."
    curl -fsSL -o "$tmp/vor.tar.gz" "https://github.com/$REPO/archive/refs/tags/$TAG.tar.gz" ||
      die "download failed"
    mkdir -p "$DIR/client-$TAG"
    tar -xzf "$tmp/vor.tar.gz" -C "$DIR/client-$TAG" --strip-components=1 ||
      die "extraction failed"
    rm -rf "$tmp"
    src_dir=$DIR/client-$TAG
  fi
  ok "integration files in $src_dir"

  local linkcfg=${XDG_CONFIG_HOME:-$HOME/.config}/vor/link.json
  if [[ $CLIENT_UPDATE == yes && -f $linkcfg ]]; then   # an update: the pairing stays
    CLIENT=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['server'])" "$linkcfg")
    LINK_PORT=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('port', 18094))" "$linkcfg")
    ok "kept the pairing with $CLIENT"
  else
  step "Pairing with the server"
  # asked only now, after the slow steps, so a fresh code does not run out while the installer works
  if [[ -z $CLIENT ]]; then
    open_tty
    printf '\n%sVÖR server address (on its Settings page → Devices and apps, e.g. https://192.0.2.10:8094):%s ' "$B" "$R"
    read -r CLIENT < "$TTY" || CLIENT=
    [[ $CLIENT =~ ^https:// ]] || die "the address starts with https:// (a VÖR server on the network uses HTTPS; the address is on its Settings page)"
    CLIENT=${CLIENT%/}
  fi
  ok "server: $CLIENT"
  local tries=0
  while true; do
    if [[ -z $PAIR_CODE ]]; then
      [[ $YES == 1 ]] && die "give --code CODE (on the server: Settings → Devices and apps → Add a device)"
      open_tty
      printf '\n%sOn the server open Settings → Devices and apps → Add a device, then type the code here:%s ' "$B" "$R"
      read -r PAIR_CODE < "$TTY" || die "no answer: run the installer again"
      [[ -n $PAIR_CODE ]] || continue
    fi
    if python3 "$src_dir/integrations/link/vor_link.py" pair --server "$CLIENT" --code "$PAIR_CODE" --name "$(uname -n)" --port "$LINK_PORT"; then
      ok "paired"; break
    fi
    tries=$((tries + 1)); PAIR_CODE=
    [[ $YES == 1 || $tries -ge 3 ]] && die "pairing failed: check the address and use a fresh code (each code works once, for 10 minutes)"
    warn "pairing failed: make a fresh code on the server and try again"
  done
  fi

  step "Starting the VÖR link"
  python3 "$src_dir/integrations/link/vor_link.py" install-service ||
    die "could not install the link service"
  local waited=0
  while (( waited < 15 )); do
    if curl -fsS --max-time 2 http://127.0.0.1:$LINK_PORT/health >/dev/null 2>&1; then
      ok "link running on http://127.0.0.1:$LINK_PORT"
      break
    fi
    sleep 1
    waited=$((waited + 1))
  done
  if (( waited >= 15 )); then
    warn "the link did not answer yet: start it with: python3 $src_dir/integrations/link/vor_link.py serve"
  fi

  step "Installing the client tools"
  local args=(--remote http://127.0.0.1:$LINK_PORT --force --bin-dir "$HOME/.local/bin")
  [[ $NO_MCP == yes ]]     && args+=(--no-mcp)
  [[ $NO_LAUNCHER == yes ]] && args+=(--no-launcher)
  "$src_dir/integrations/claude-code/install.sh" "${args[@]}" ||
    die "the client install failed"
  ok "client tools installed"
  [[ -n ${TAG:-} ]] || TAG=$(git -C "$src_dir" describe --tags 2>/dev/null || echo source)
  write_command client "$src_dir"
  ok "command ~/.local/bin/vor (vor status, vor update)"
}

finish_client() {
  step "Done"
  say "  Server           $CLIENT"
  say "  Link             http://127.0.0.1:$LINK_PORT"
  say "                   any app: base URL http://127.0.0.1:$LINK_PORT/v1, any key"
  say "  Use it           in Claude Code, ask it to 'use VÖR' or call the ask_vor tool"
  say "                   ${B}vor-claude$R starts a whole Claude Code session on VÖR"
  say "  Remove access    on the server, Settings → Devices and apps → Remove"
  say "  Nothing else     no GPU driver, model or engine was installed on this machine"
  say ""
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *)
      say "  ! the commands are in ~/.local/bin, which this shell does not have on its PATH yet:"
      say "    log out and back in, or run: source ~/.profile"
      say ""
      ;;
  esac
  say "  ${D}VÖR: $TAGLINE$R"
  say ""
}

summary() {
  step "Ready to install"
  say "  Install folder   $DIR"
  say "  Engine           $([[ $ENGINE == source ]] && echo "built from source ($TAG)" || echo "release $TAG")"
  say "  Model            $MODEL_NAME"
  if [[ $MODEL_FROM != vor && -f $PACK ]]; then say "  Model source     already installed (checksum check only)"; else case $MODEL_FROM in
    download) say "  Model source     download $(gb "$SRC_SIZE") from Hugging Face ($SRC_REPO), convert, verify" ;;
    gguf)     say "  Model source     the GGUF files in $GGUF_DIR (convert, verify)" ;;
    vor)      say "  Model source     $VOR_FILE (checksum check only)" ;;
  esac; fi
  say "  Model file       $PACK"
  say "  Profile          $PROFILE ($PROFILE_WHY)"
  say "  Claude Code      $([[ $SKILL == yes ]] && echo 'VÖR skill' || echo 'not installed')"
  say "  Command          ~/.local/bin/vor"
  if [[ $YES != 1 ]]; then
    choose "Start the installation?" 1 "Yes" "No, stop here"
    [[ $CHOICE == 1 ]] || { say "Nothing was installed besides $ROOT (remove it if you like)."; exit 0; }
  fi
}

# ----------------------------------------------------------------------------------------------------------- engine
release_info() {   # -> TAG, URL_ARCHIVE, URL_SUMS (the newest published release, or --version)
  local out
  out=$(curl -fsSL "https://api.github.com/repos/$REPO/releases" | python3 -c '
import json, sys
want = sys.argv[1]
rels = [r for r in json.load(sys.stdin) if not r["draft"] and (not want or r["tag_name"] == want)]
if not rels: sys.exit(1)
r = rels[0]; a = {x["name"]: x["browser_download_url"] for x in r["assets"]}; t = r["tag_name"]
print(t); print(a.get(f"vor-{t}-linux-x64.tar.gz", "-")); print(a.get("SHA256SUMS.txt", "-"))' "$VERSION") ||
    die "no VÖR release ${VERSION:+$VERSION }found on GitHub"
  { read -r TAG; read -r URL_ARCHIVE; read -r URL_SUMS; } <<< "$out"
  [[ $URL_ARCHIVE != - && $URL_SUMS != - ]] || die "release $TAG has no Linux archive"
}

fetch_engine_source() {   # the release archive (extracted) or a source checkout; sets TAG and ROOT
  mkdir -p "$DIR/downloads"
  case $ENGINE in
    archive)
      TAG=$(basename "$ARCHIVE" | sed -nE 's/^vor-(v[^-]+(-[a-z]+\.[0-9]+)?)-linux-x64\.tar\.gz$/\1/p')
      [[ -n $TAG ]] || die "$ARCHIVE is not a VÖR release archive"
      local sums; sums=$(dirname "$ARCHIVE")/SHA256SUMS.txt
      if [[ -f $sums ]]; then (cd "$(dirname "$ARCHIVE")" && grep " $(basename "$ARCHIVE")\$" SHA256SUMS.txt | sha256sum -c --quiet) ||
        die "$ARCHIVE does not match SHA256SUMS.txt"; fi
      extract "$ARCHIVE" ;;
    release)
      release_info
      local f=$DIR/downloads/vor-$TAG-linux-x64.tar.gz
      say "  downloading the VÖR $TAG engine..."
      curl -fsSL -o "$f" "$URL_ARCHIVE" && curl -fsSL -o "$DIR/downloads/SHA256SUMS.txt" "$URL_SUMS" ||
        die "download failed"
      (cd "$DIR/downloads" && grep " $(basename "$f")\$" SHA256SUMS.txt | sha256sum -c --quiet) || die "the download is damaged (checksum mismatch)"
      extract "$f" ;;
    source)
      need_packages git:git
      if command -v podman >/dev/null || command -v docker >/dev/null; then need_packages rsync:rsync
      else need_packages cmake:cmake ninja:ninja-build g++:build-essential; fi
      TAG=${VERSION:-$(git ls-remote --tags --sort=-v:refname "https://github.com/$REPO" 'v*' | grep -v '\^{}' |
        sed -n 1p | sed 's#.*refs/tags/##')}
      [[ -n $TAG ]] || die "no release tag found in github.com/$REPO"
      SRC=$DIR/src
      if [[ -d $SRC/.git ]]; then git -C "$SRC" fetch -q --tags origin && git -C "$SRC" checkout -q "$TAG"
      else git clone -q --branch "$TAG" "https://github.com/$REPO" "$SRC"; fi
      ROOT=$SRC ;;
  esac
}

extract() {
  local top; top=$(tar -tzf "$1" | sed -n 1p | cut -d/ -f1)
  [[ $top == vor-* ]] || die "unexpected archive layout"
  if [[ ! -x $DIR/$top/bin/vor ]]; then tar -xzf "$1" -C "$DIR"; fi
  ROOT=$DIR/$top
}

# ~/.local/bin/vor: `vor update` (manual only: nothing checks for updates by itself) runs tools/vor_update.py; on a
# full install every other command is the engine, on a client the link's status. installed.json says which and the
# version, so `vor update` knows what to fetch.
write_command() {   # MODE: full | client;  TOOLS: the folder holding tools/vor_update.py
  local mode=$1 tools=${2:-$DIR/current} f="$HOME/.local/bin/vor"
  mkdir -p "$HOME/.local/bin" "$DIR"; rm -f "$f"
  python3 - "$DIR/installed.json" "$mode" "${TAG:-unknown}" "$REPO" <<'PY'
import json, sys
out, mode, tag, repo = sys.argv[1:]
open(out, "w").write(json.dumps({"mode": mode, "version": tag, "repo": repo}, indent=1) + "\n")
PY
  if [[ $mode == full ]]; then
    cat > "$f" <<CMD
#!/usr/bin/env bash
# VÖR command (written by install.sh). vor update [--check] [--yes] [--version TAG]; everything else is the engine.
case "\${1:-}" in update|upgrade) shift; exec python3 "$DIR/current/tools/vor_update.py" --home "$DIR" "\$@" ;; esac
exec "$DIR/current/bin/vor" "\$@"
CMD
  else
    cat > "$f" <<CMD
#!/usr/bin/env bash
# VÖR command on a client (written by install.sh). vor update [--check] [--yes]; vor status: the link and the server.
case "\${1:-}" in
  update|upgrade) shift; exec python3 "$tools/tools/vor_update.py" --home "$DIR" "\$@" ;;
  status) exec python3 "$tools/integrations/link/vor_link.py" status ;;
  *) echo "This computer has the VÖR client only (the engine runs on the server). Commands: vor status, vor update." >&2; exit 2 ;;
esac
CMD
  fi
  chmod +x "$f"
}

install_engine() {
  if [[ $ENGINE == source ]]; then
    step "Building VÖR from source"
    local out=$SRC/dist
    if command -v podman >/dev/null || command -v docker >/dev/null; then
      need_packages rsync:rsync
      command -v podman >/dev/null || export CONTAINER=docker
      "$SRC/tools/build_in_container.sh" --tag "$TAG" --out "$out" || die "the build failed (logs in $out)"
    else
      need_packages cmake:cmake ninja:ninja-build g++:build-essential
      local cuda; cuda=$("$SRC/tools/cuda_toolchain.sh" "$SRC/.cuda")
      cmake -S "$SRC" -B "$SRC/build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DVOR_MODELS=qwen4exp \
        -DCMAKE_CUDA_ARCHITECTURES=89 -DCUDAToolkit_ROOT="$cuda" -DCMAKE_CUDA_COMPILER="$cuda/bin/nvcc" > "$DIR/build.log"
      cmake --build "$SRC/build" -j "$(nproc)" >> "$DIR/build.log" 2>&1 || die "the build failed (log: $DIR/build.log)"
      command -v patchelf >/dev/null && patchelf --set-rpath '$ORIGIN/../lib' "$SRC"/bin/vor*
      python3 "$SRC/tools/package_release.py" --tag "$TAG" --platform linux-x64 --out "$out" >/dev/null
    fi
    extract "$(ls -t "$out"/vor-*-linux-x64.tar.gz | sed -n 1p)"
    ok "built"
  fi
  ln -sfn "$(basename "$ROOT")" "$DIR/current"
  write_command full
  ok "engine $TAG in $ROOT"
}

install_runtime() {
  step "Installing the runtime (NVIDIA CUDA libraries and Python packages, from their official sources)"
  if [[ ! -e $ROOT/lib/libcublas.so.13 ]]; then
    "$ROOT/tools/cuda_toolchain.sh" "$ROOT/.cuda" --runtime > "$DIR/runtime.log" 2>&1 &
    progress $! "downloading NVIDIA's CUDA libraries (about 1 GB)" 0 || die "could not install NVIDIA's CUDA libraries (log: $DIR/runtime.log)"
    ln -sfn .cuda/cuda/lib64 "$ROOT/lib"
  fi
  ok "CUDA runtime and cuBLAS (pinned versions) in $ROOT/lib"
  if [[ ! -x $ROOT/.venv/bin/python ]]; then
    python3 -m venv "$ROOT/.venv" || die "could not create a Python environment. On Ubuntu: sudo apt install python3-venv"
  fi
  "$ROOT/.venv/bin/pip" install --quiet --disable-pip-version-check -r "$ROOT/requirements.txt" > "$DIR/pip.log" 2>&1 &
  progress $! "installing the Python packages" 0 || die "could not install the Python packages (log: $DIR/pip.log)"
  ok "Python packages in $ROOT/.venv"
  local v; v=$("$ROOT/bin/vor" --version 2>&1) || die "the engine does not start: $v"
  ok "vor --version: $v"
}

# ------------------------------------------------------------------------------------------------------------ model
checksum() {   # FILE SHA256 LABEL: true when it matches
  local out=$DIR/.sha256.$$
  sha256sum "$1" > "$out" &
  local p=$!
  progress $p "$3" "$(size_of "$1")" read_pos $p "$1" || { rm -f "$out"; return 1; }
  local got; got=$(cut -d' ' -f1 "$out"); rm -f "$out"
  [[ $got == "$2" ]]
}

install_model() {
  step "Installing the model: $MODEL_NAME"
  if [[ -f $PACK && $MODEL_FROM != vor ]]; then say "  $PACK already exists; checking it"; MODEL_FROM=existing; fi
  case $MODEL_FROM in
    download)
      local src=$MODELS/source i
      for i in "${!SRC_PATHS[@]}"; do
        local f=$src/$(basename "${SRC_PATHS[i]}")
        mkdir -p "$src"
        if [[ ! -f $f ]]; then
          say "  downloading $(basename "$f") ($(gb "${SRC_SIZES[i]}"); if it stops, run the installer again and it resumes)"
          curl -fsSL --retry 5 --retry-delay 5 -C - -o "$f.part" \
            "https://huggingface.co/$SRC_REPO/resolve/$SRC_REV/${SRC_PATHS[i]}" &
          progress $! "download $((i + 1))/${#SRC_PATHS[@]}" "${SRC_SIZES[i]}" size_of "$f.part" ||
            die "the download stopped; run the installer again to resume it"
          mv "$f.part" "$f"
        fi
      done
      GGUF_DIR=$src ;;
  esac
  if [[ $MODEL_FROM == download || $MODEL_FROM == gguf ]]; then
    local i; for i in "${!SRC_PATHS[@]}"; do
      local f=$GGUF_DIR/$(basename "${SRC_PATHS[i]}")
      [[ $(stat -c %s "$f") == "${SRC_SIZES[i]}" ]] && checksum "$f" "${SRC_SHAS[i]}" "checking GGUF $((i + 1))/${#SRC_PATHS[@]}" ||
        die "$f is not the expected file (size or checksum differs)$([[ $MODEL_FROM == download ]] && echo '; delete it and run the installer again')"
    done
    ok "GGUF files verified"
    awk -v r="$RAM_GIB" -v n="$CONVERT_RAM" 'BEGIN { exit !(r >= n + 4) }' || warn "the conversion needs about $CONVERT_RAM GB of RAM; close other programs"
    local first=$GGUF_DIR/$(basename "${SRC_PATHS[0]}") py=$ROOT/.venv/bin/python conv=$ROOT/tools/convert/convert.py
    rm -f "$PACK.part" "$(dirname "$PACK")/.$(basename "$PACK").part".*.partial   # an interrupted earlier conversion
    "$py" "$conv" --gguf "$first" "${CONVERT_ARGS[@]}" --out "$PACK.part" > "$DIR/convert.log" 2>&1 &
    progress $! "converting to the VÖR format" "$MODEL_SIZE" partial_size "$PACK.part" || die "the conversion failed (log: $DIR/convert.log)"
    mv "$PACK.part" "$PACK"
    ok "converted"
    "$py" "$conv" --gguf "$first" --no-vision --verify "$PACK" > "$DIR/verify.log" 2>&1 &
    progress $! "comparing every tensor with the source (a few minutes)" 0 && grep -q ' 0 differ' "$DIR/verify.log" ||
      die "the converted model does not match its source (log: $DIR/verify.log)"
    ok "verified tensor by tensor"
  fi
  checksum "$PACK" "$MODEL_SHA" "checking the model file's checksum" || die "$PACK does not match the reference checksum"
  ok "$PACK matches the reference exactly"
  if [[ $MODEL_FROM == download && $KEEP_GGUF == no ]]; then
    rm -rf "$MODELS/source"; ok "GGUF files deleted"
  fi
}

# ----------------------------------------------------------------------------------------------------------- config
write_config() {
  [[ ${MACHINE_PROFILE:-no} == yes ]] && write_machine_profile
  CONFIG=$DIR/config.json
  local kept; kept=$(python3 - "$CONFIG" "$PACK" "$PROFILE" "$PORT" "$ROOT/profiles" "${PROFILE_FROM_FLAG:-no}" <<'PY'
import json, os, sys
cfg_path, pack, profile, port, prof_dir, from_flag = sys.argv[1:]
try:
    cfg = json.load(open(cfg_path))         # a rerun (upgrade) keeps what the user set: settings page, edits
except (OSError, ValueError):
    cfg = None
if not isinstance(cfg, dict) or not isinstance(cfg.get("models"), list) or not cfg["models"]:
    cfg = {"version": 2, "models": [{"model": pack, "vision": "off"}], "engine": {"profile": profile, "spec": 0},
           "server": {"host": "127.0.0.1", "port": int(port)}}
    print("new")
else:
    cfg["models"][0]["model"] = pack
    engine = cfg.setdefault("engine", {})
    old = engine.get("profile")
    if from_flag == "yes" or not old or not os.path.exists(os.path.join(prof_dir, f"{old}.json")):
        engine["profile"] = profile
        if "max-context" in engine:          # stays after the profile: a later engine word wins
            engine["max-context"] = engine.pop("max-context")
    print(f"kept:{engine['profile']}")
tmp = cfg_path + ".tmp"
json.dump(cfg, open(tmp, "w"), indent=1)
os.replace(tmp, cfg_path)
PY
)
  case $kept in
    new) ok "settings in $CONFIG" ;;
    kept:*) PROFILE=${kept#kept:}; ok "settings in $CONFIG (kept from before; profile $PROFILE)" ;;
  esac
}

install_skill() {
  step "Installing the VÖR skill for Claude Code"
  local mem; mem=$(awk -v r="$RAM_GIB" 'BEGIN { printf "%dG", r - 4 }')
  "$ROOT/integrations/claude-code/install.sh" --model "$PACK" --profile "$PROFILE" --port "$PORT" --memory-max "$mem" --force ||
    warn "the skill could not be installed; see the message above"
}

test_question() {
  step "Asking the model a test question"
  if curl -fs "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then warn "port $PORT is in use; skipping the test"; return; fi
  local used; used=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | sed -n 1p)
  if ((used > 1024)); then warn "the GPU is busy ($used MiB in use by other programs); skipping the test"; return; fi
  say "  starting VÖR (the first start reads the model from disk and can take a few minutes)..."
  "$ROOT/bin/vor" serve --config "$CONFIG" > "$DIR/test-serve.log" 2>&1 &
  local pid=$! t=0
  trap 'kill $pid 2>/dev/null; wait $pid 2>/dev/null' EXIT
  until curl -fs "http://127.0.0.1:$PORT/health" 2>/dev/null |
        python3 -c 'import json,sys; h=json.load(sys.stdin); sys.exit(not (h.get("loaded") is True and not h.get("loading")))' 2>/dev/null; do
    kill -0 $pid 2>/dev/null || { warn "VÖR stopped while starting (log: $DIR/test-serve.log)"; return; }
    sleep 3; t=$((t + 3)); ((t < 1800)) || { warn "VÖR did not start within 30 minutes (log: $DIR/test-serve.log)"; return; }
  done
  ok "VÖR is ready ($t s)"
  local q="In one sentence: what is the capital of Norway, and what is it known for?"
  local a; a=$(curl -fs "http://127.0.0.1:$PORT/v1/chat/completions" -H 'Content-Type: application/json' \
    -d "{\"messages\":[{\"role\":\"user\",\"content\":\"$q\"}],\"max_tokens\":80,\"temperature\":0,\"reasoning_budget\":0}" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["content"].strip())') || a=
  kill $pid 2>/dev/null; wait $pid 2>/dev/null || true; trap - EXIT
  if [[ -n $a ]]; then say "  Q: $q"; say "  A: $a"; ok "the model answers"; else warn "no answer (log: $DIR/test-serve.log)"; fi
}

finish() {
  step "Done"
  say "  Start VÖR        ${B}vor serve --config $CONFIG$R"
  say "                   (Ctrl+C stops it; the first start reads the model from disk and takes a minute or more)"
  say "  While it runs    http://127.0.0.1:$PORT/    status page: memory, speed, requests"
  say "                   http://127.0.0.1:$PORT/v1  OpenAI and Anthropic compatible API, for any client"
  say "  Settings         $CONFIG"
  say "                   profile, port and the server's options; restart VÖR after a change"
  say "  Profiles         ${B}vor profiles$R lists them; ${B}vor profiles use NAME$R switches"
  [[ $SKILL == yes ]] && say "  Claude Code      ${B}vor-claude$R runs Claude Code on VÖR; in a normal Claude Code session, ask it to use the VÖR skill"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) warn "add ~/.local/bin to your PATH: echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.bashrc" ;; esac
  say "  Uninstall        rm -rf $DIR ~/.local/bin/vor$([[ $SKILL == yes ]] && echo ' ~/.claude/skills/vor ~/.config/vor ~/.local/bin/vor-skill ~/.local/bin/vor-claude')"
  [[ $MODELS != "$DIR"/* ]] && say "                   and the model: $PACK"
  say ""
  say "  ${D}VÖR: $TAGLINE$R"
  say ""
}

main "$@"
