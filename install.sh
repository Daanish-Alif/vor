#!/usr/bin/env bash
# VÖR installer: Linux x86-64 and Linux inside WSL2, NVIDIA RTX 40 series.
#
#   curl -fsSL https://raw.githubusercontent.com/Daanish-Alif/vor/main/install.sh | bash
#
# Asks a few questions, one at a time, then installs everything into one folder (default ~/.local/share/vor) and one
# command (~/.local/bin/vor). Nothing is installed system-wide and nothing needs sudo. Options, for scripted installs:
#
#   --yes                 take the default answer to every question
#   --dir DIR             install folder                       --models-dir DIR   where the model file goes
#   --version TAG         release to install (default: newest)  --source           build from source instead
#   --archive FILE        install this release archive (a local file) instead of downloading one
#   --gguf-dir DIR        use GGUF files already on disk        --vor-file FILE    use a converted .vor already on disk
#   --profile ID          launch profile (default: the best one for this machine)
#   --skill | --no-skill  install the Claude Code skill or not  --keep-gguf        keep the GGUF files after converting
#   --no-test             skip the test question at the end
#
# Run it again to upgrade: it keeps the model and settings.
set -euo pipefail

REPO=Daanish-Alif/vor
PORT=8094

main() {
  setup_terminal
  trap 'printf "\n%sError:%s the installer stopped unexpectedly (install.sh line %s). Run it again; it continues where it stopped.\n" "$E" "$R" "$LINENO" >&2' ERR
  parse_args "$@"
  banner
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
step() { printf '\n%s==>%s %s%s%s\n' "$C" "$R" "$B" "$*" "$R"; }
ok()   { printf '  %s✓%s %s\n' "$G" "$R" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$R" "$*"; }
die()  { printf '\n%sError:%s %s\n' "$E" "$R" "$*" >&2; exit 1; }
gb()   { awk -v b="$1" 'BEGIN { printf "%.1f GB", b / 1e9 }'; }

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
  if (($# == 1)); then CHOICE=1; printf '\n%s%s%s %s\n' "$B" "${q%\?}:" "$R" "$1"; return; fi   # nothing to choose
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
      -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]:-/dev/null}" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) die "unknown option $1 (see --help)" ;;
    esac
  done
}

banner() {
  printf '\n%sVÖR%s  local inference, exact weights\n' "$B" "$R"
  say "${D}This installs the VÖR Engine, a model and its launch profile for your user. Nothing needs sudo.$R"
}

# --------------------------------------------------------------------------------------------------------- preflight
preflight() {
  step "Checking this machine"
  [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die "VÖR needs Linux on x86-64 (or WSL2 on Windows)."
  WSL=no; grep -qi microsoft /proc/version 2>/dev/null && WSL=yes
  ok "Linux $(uname -r | cut -d- -f1)$([[ $WSL == yes ]] && echo ', inside WSL2')"

  for t in curl tar sha256sum awk python3; do command -v $t >/dev/null || die "'$t' is missing. On Ubuntu: sudo apt install $t"; done

  command -v nvidia-smi >/dev/null || die "no NVIDIA driver found (nvidia-smi is missing).$([[ $WSL == yes ]] &&
    echo ' In WSL2, install the NVIDIA driver on Windows; never inside WSL.')"
  local gpu; gpu=$(nvidia-smi --query-gpu=name,memory.total,compute_cap,driver_version --format=csv,noheader,nounits | sed -n 1p)
  IFS=, read -r GPU_NAME VRAM_MIB CC DRIVER <<< "$gpu"
  GPU_NAME=$(echo $GPU_NAME); VRAM_MIB=${VRAM_MIB// /}; CC=${CC// /}; DRIVER=${DRIVER// /}
  VRAM_GB=$(( (VRAM_MIB + 512) / 1024 ))
  [[ $CC == 8.9 ]] || die "$GPU_NAME is not supported yet: VÖR alpha runs on RTX 40 series (Ada) GPUs only."
  (( ${DRIVER%%.*} >= 580 )) || die "NVIDIA driver $DRIVER is too old: VÖR needs the R580 driver or newer."
  ok "$GPU_NAME, $VRAM_GB GB VRAM, driver $DRIVER"

  RAM_GIB=$(awk '/MemTotal/ { printf "%.1f", $2 / 1048576 }' /proc/meminfo)
  awk -v r="$RAM_GIB" 'BEGIN { exit !(r >= 28) }' || die "$RAM_GIB GiB of RAM is not enough: VÖR needs 32 GB or more.$(
    [[ $WSL == yes ]] && echo ' In WSL2, raise the limit in %UserProfile%\.wslconfig (see the README).')"
  ok "$RAM_GIB GiB RAM"

  GLIBC=$(getconf GNU_LIBC_VERSION | awk '{print $2}')
  python3 - "$GLIBC" <<'PY' || PY_BAD=1
import sys, venv, ensurepip
sys.exit(sys.version_info < (3, 12))
PY
  [[ -z ${PY_BAD:-} ]] || die "VÖR needs Python 3.12 or newer with venv. On Ubuntu: sudo apt install python3-venv"
  ok "Python $(python3 -c 'import platform; print(platform.python_version())'), glibc $GLIBC"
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
for m in json.load(open(sys.argv[1]))['models']: print(f\"{m['name']}: {m['summary']}\")" "$cat")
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

  # where the model comes from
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
      3) MODEL_FROM=vor; ask_path "Path of the .vor file?" "$HOME/$MODEL_FILE"; VOR_FILE=$(realpath "$ANSWER") ;;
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

  # launch profile: the profiles this machine can hold, best first
  local fit=() i
  for i in "${!PROFILE_IDS[@]}"; do
    if ((VRAM_GB >= PROFILE_VRAM[i])) && awk -v r="$RAM_GIB" -v n="${PROFILE_RAM[i]}" 'BEGIN { exit !(r >= n * 0.9) }'; then
      fit+=("$i"); fi
  done
  if [[ -n $PROFILE ]]; then
    [[ -f $ROOT/profiles/$PROFILE.json ]] || die "no profile $PROFILE"
  elif ((${#fit[@]} == 0)); then
    local needs="" seen=" " i
    for i in "${!PROFILE_IDS[@]}"; do
      local k="${PROFILE_VRAM[i]}/${PROFILE_RAM[i]}"; [[ $seen == *" $k "* ]] && continue; seen+="$k "
      needs+="${needs:+, or }${PROFILE_VRAM[i]} GB VRAM with ${PROFILE_RAM[i]} GB RAM"
    done
    local hint=""
    ((VRAM_GB >= 8)) && [[ $WSL == yes ]] && hint=" WSL2 gives Linux only half of the Windows RAM by default: raise it in %UserProfile%\.wslconfig ([wsl2] memory=56GB, swap=0), run 'wsl --shutdown' in PowerShell, then run this installer again."
    die "no launch profile fits this machine yet ($VRAM_GB GB VRAM, $RAM_GIB GiB RAM visible to Linux). The profiles need $needs.$hint"
  else
    local labels=(); for i in "${fit[@]}"; do labels+=("${PROFILE_LABELS[i]}"); done
    choose "Which launch profile? (all give the same exact answers on the reference test; they differ in speed and in how they share GPU, RAM and SSD)" 1 "${labels[@]}"
    PROFILE=${PROFILE_IDS[${fit[$((CHOICE - 1))]}]}
  fi

  # Claude Code skill
  if [[ -z $SKILL ]]; then
    if command -v claude >/dev/null; then
      choose "Install the VÖR skill for Claude Code? (Claude Code can then ask the local model)" 1 "Yes" "No"
      SKILL=$([[ $CHOICE == 1 ]] && echo yes || echo no)
    else SKILL=no; fi
  fi
}

summary() {
  step "Ready to install"
  say "  Install folder   $DIR"
  say "  Engine           $([[ $ENGINE == source ]] && echo "built from source ($TAG)" || echo "release $TAG")"
  say "  Model            $MODEL_NAME"
  if [[ $MODEL_FROM != vor && -f $PACK ]]; then say "  Model source     already installed (checksum check only)"; else case $MODEL_FROM in
    download) say "  Model source     download $(gb "$SRC_SIZE") from Hugging Face ($SRC_REPO), convert, verify" ;;
    gguf)     say "  Model source     the GGUF files in $GGUF_DIR (convert, verify)" ;;
    vor)      say "  Model source     $VOR_FILE (verify)" ;;
  esac; fi
  say "  Model file       $PACK"
  say "  Profile          $PROFILE"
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
      command -v git >/dev/null || die "building from source needs git"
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

install_engine() {
  if [[ $ENGINE == source ]]; then
    step "Building VÖR from source"
    local out=$SRC/dist
    if command -v podman >/dev/null || command -v docker >/dev/null; then
      command -v podman >/dev/null || export CONTAINER=docker
      "$SRC/tools/build_in_container.sh" --tag "$TAG" --out "$out" || die "the build failed (logs in $out)"
    else
      for t in cmake ninja g++; do command -v $t >/dev/null || die "building needs $t (or Podman). On Ubuntu: sudo apt install build-essential cmake ninja-build"; done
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
  mkdir -p "$HOME/.local/bin" && ln -sfn "$DIR/current/bin/vor" "$HOME/.local/bin/vor"
  ok "engine $TAG in $ROOT"
}

install_runtime() {
  step "Installing the runtime (NVIDIA CUDA libraries and Python packages, from their official sources)"
  if [[ ! -e $ROOT/lib/libcublas.so.13 ]]; then
    "$ROOT/tools/cuda_toolchain.sh" "$ROOT/.cuda" --runtime > /dev/null || die "could not install NVIDIA's CUDA libraries"
    ln -sfn .cuda/cuda/lib64 "$ROOT/lib"
  fi
  ok "CUDA runtime and cuBLAS (pinned versions) in $ROOT/lib"
  if [[ ! -x $ROOT/.venv/bin/python ]]; then
    python3 -m venv "$ROOT/.venv" || die "could not create a Python environment. On Ubuntu: sudo apt install python3-venv"
  fi
  "$ROOT/.venv/bin/pip" install --quiet --disable-pip-version-check -r "$ROOT/requirements.txt" || die "could not install the Python packages"
  ok "Python packages in $ROOT/.venv"
  local v; v=$("$ROOT/bin/vor" --version 2>&1) || die "the engine does not start: $v"
  ok "vor --version: $v"
}

# ------------------------------------------------------------------------------------------------------------ model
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
          say "  downloading $(basename "$f") ($(gb "${SRC_SIZES[i]}"); an interrupted download resumes when you run the installer again)"
          curl -fL --retry 5 --retry-delay 5 -C - $([[ -t 1 ]] && echo --progress-bar || echo -sS) -o "$f.part" \
            "https://huggingface.co/$SRC_REPO/resolve/$SRC_REV/${SRC_PATHS[i]}" || die "download failed; run the installer again to resume"
          mv "$f.part" "$f"
        fi
      done
      GGUF_DIR=$src ;;
  esac
  if [[ $MODEL_FROM == download || $MODEL_FROM == gguf ]]; then
    say "  checking the GGUF files..."
    local i; for i in "${!SRC_PATHS[@]}"; do
      local f=$GGUF_DIR/$(basename "${SRC_PATHS[i]}")
      [[ $(stat -c %s "$f") == "${SRC_SIZES[i]}" && $(sha256sum "$f" | cut -d' ' -f1) == "${SRC_SHAS[i]}" ]] ||
        die "$f is not the expected file (size or checksum differs)$([[ $MODEL_FROM == download ]] && echo '; delete it and run the installer again')"
    done
    ok "GGUF files verified"
    awk -v r="$RAM_GIB" -v n="$CONVERT_RAM" 'BEGIN { exit !(r >= n + 4) }' || warn "the conversion needs about $CONVERT_RAM GB of RAM; close other programs"
    say "  converting to the VÖR format (a few minutes)..."
    local first=$GGUF_DIR/$(basename "${SRC_PATHS[0]}") py=$ROOT/.venv/bin/python conv=$ROOT/tools/convert/convert.py
    "$py" "$conv" --gguf "$first" "${CONVERT_ARGS[@]}" --out "$PACK.part" > "$DIR/convert.log" 2>&1 ||
      die "the conversion failed (log: $DIR/convert.log)"
    mv "$PACK.part" "$PACK"
    "$py" "$conv" --gguf "$first" --no-vision --verify "$PACK" > "$DIR/verify.log" 2>&1 && grep -q ' 0 differ' "$DIR/verify.log" ||
      die "the converted model does not match its source (log: $DIR/verify.log)"
    ok "converted and verified tensor by tensor"
  fi
  say "  checking the model file's checksum..."
  [[ $(sha256sum "$PACK" | cut -d' ' -f1) == "$MODEL_SHA" ]] || die "$PACK does not match the reference checksum"
  ok "$PACK matches the reference exactly"
  if [[ $MODEL_FROM == download && $KEEP_GGUF == no ]]; then
    rm -rf "$MODELS/source"; ok "GGUF files deleted"
  fi
}

# ----------------------------------------------------------------------------------------------------------- config
write_config() {
  CONFIG=$DIR/config.json
  python3 - "$CONFIG" "$PACK" "$PROFILE" "$PORT" <<'PY'
import json, sys
cfg, pack, profile, port = sys.argv[1:]
json.dump({"version": 2,
           "models": [{"model": pack, "vision": "off"}],
           "engine": {"profile": profile, "spec": 0},
           "server": {"host": "127.0.0.1", "port": int(port)}}, open(cfg, "w"), indent=1)
PY
  ok "settings in $CONFIG"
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
  say "  Start VÖR:     ${B}vor serve --config $CONFIG$R"
  say "  Then open      http://127.0.0.1:$PORT  (chat in the browser; OpenAI and Anthropic APIs on the same address)"
  [[ $SKILL == yes ]] && say "  Claude Code:   ask it to use the VÖR skill, or run ${B}vor-skill start$R"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) warn "add ~/.local/bin to your PATH: echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.bashrc" ;; esac
  say "  Uninstall:     rm -rf $DIR ~/.local/bin/vor$([[ $SKILL == yes ]] && echo ' ~/.claude/skills/vor ~/.config/vor ~/.local/bin/vor-skill ~/.local/bin/vor-claude')"
  [[ $MODELS != "$DIR"/* ]] && say "                 and the model: $PACK"
  say ""
}

main "$@"
