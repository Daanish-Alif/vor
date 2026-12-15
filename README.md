# VÖR

**Computation optimized for maximum fidelity.**

VÖR runs large mixture-of-experts language models on one consumer NVIDIA GPU at long context, **without changing the
model's weights**. Experts are placed across three tiers: the GPU, system RAM and NVMe SSD. The KV cache streams
between VRAM and RAM. Precision and context are never reduced silently to make a model fit.

> **Status: v0.1.0-alpha.3, in development.** Linux x86-64 with an NVIDIA Ada GPU (sm_89) is the tested target.
> WSL2 is being validated. Native Windows is planned for a later release.

## What it runs today

| Model | Weights | Context | Tested on |
|---|---|---|---|
| Qwen4-35B-A3B | Unsloth UD-Q8_K_XL, exact (byte-identical tensors) | 256K | Test bench A: 16 GB RTX 40 series GPU, 32 GB RAM |

More models will be added as they are tested.

## Profiles

A profile is a complete, versioned launch recipe: engine settings plus the expert rank lists.

| Profile | GPU expert ranking | RAM/SSD ranking | Status | Notes |
|---|---|---|---|---|
| `c14.1` | general | coding | **default** | fastest; decoding matches `c4.2` on the reference fingerprint |
| `c4.2` | general | general | stable | the conservative choice; highest score on the exact-260K context test |
| `c6.1` | coding | coding | experimental | |
| `c17` | general | coding | experimental | for 8 GB GPUs: C14.1's ranking, 24K tokens of the conversation in VRAM |

Every profile keeps a conversation cache (RAM and disk): a conversation that comes back, also after a restart, is
read from the cache in about a second instead of being read again. What changed in each profile: `CHANGELOG.md`.

Each profile names the hardware it was tuned for, for example `c14.1-ctx256k-res32k-vram16gb-ram32gb` (16 GB of VRAM, 32 GB of RAM).
The installer gives a machine with that GPU and RAM its tuned profile. Any other machine gets an auto-fitted C14.1 named after
its own VRAM and RAM, for example `c14.1-ctx256k-res32k-auto-vram8gb-ram62gb`: C14.1's ranking and exact math, not tuned for that machine, with
the memory budget the engine plans at each start from the memory free then.

`vor profiles` lists the installed profiles, `vor profiles use NAME` switches the config file to another one, and the
Settings page does the same in the browser.

## Install (Linux, and Linux inside WSL2)

You need an NVIDIA Ada GPU (RTX 40 series) with 8 GB of VRAM or more and the R580 driver or newer, Python 3.12+ with
venv, and about 130 GB of free space on an NVMe SSD (62 GB download plus the 64 GB converted model; the download can be
deleted afterwards).

### One-command install

```sh
curl -fsSL https://raw.githubusercontent.com/Daanish-Alif/vor/main/install.sh | bash
```

The installer checks the machine, then asks a few questions one at a time (install folder, prebuilt engine or build
from source, model, launch profile, Claude Code skill), shows a summary, and only then installs. Everything goes into
one folder (default `~/.local/share/vor`) plus the `vor` command in `~/.local/bin`. If system packages are missing
(for example `python3-venv`), it lists them in one line and runs `sudo apt install` only if you say yes. Long steps
show their progress, in a terminal and in a log file alike. It downloads:

- the VÖR engine from this repository's releases (about 60 MB, checksum-verified);
- NVIDIA's CUDA runtime and cuBLAS from NVIDIA's official Python packages (pinned versions);
- the server's Python packages (pinned, from PyPI);
- the model from Hugging Face at a pinned revision. It is checksum-verified, converted on your machine, compared
  tensor by tensor with the source, and then checksum-verified again.

Run it again to upgrade or to resume an interrupted download. `bash install.sh --help` lists the options for scripted
installs (`--yes`, `--dir`, `--gguf-dir`, `--profile`, and more).

### Using VÖR

```sh
vor serve --config ~/.local/share/vor/config.json
```

While it runs, open `http://127.0.0.1:8094/`:

- **Status**: memory, speed and requests, live.
- **Chat**: talk to the model in the browser. Streaming, stop, thinking on or off, system prompt, temperature and
  max tokens; chats are kept in your browser only.
- **Settings**: launch profile, context length, defaults for thinking and temperature, API key, and access from other
  devices. They are saved to the same `config.json`; "Save and restart" applies them. Settings can be changed only from
  this computer, or with the API key.

Only one VÖR server runs at a time. A second start, from a terminal or from Claude Code, says which one is running and
with which profile.

### Updating

```sh
vor update --check     # is there a newer release, and what changed (only contacts GitHub when you run it)
vor update             # shows the changes, asks, then installs it; keeps the model, settings and paired devices
```

It restarts the VÖR server (and on a client the VÖR link) if they were running. `vor update --version TAG` installs a
given release. VÖR never checks for updates by itself. Running the one-command install again also updates.

### Client only: use a VÖR server on your network

If a VÖR server already runs on another machine on your network, install just the client side: no GPU, no model
download, only `python3`, `curl` and `tar` needed.

#### On the server

Open the Settings page, turn on network access, then go to Devices and apps and click "Add a device". A pairing code
(8 characters, valid once for 10 minutes) appears. The server serves HTTPS with its own certificate (generated at
first start, kept in the config folder's `security/`); the fingerprint is shown on the Settings page and in the log.

#### On the other computer

```sh
curl -fsSL https://raw.githubusercontent.com/Daanish-Alif/vor/main/install.sh | bash
```

Choose "Client only". The installer does the slow steps first (Claude Code if missing, the client files), then asks for
the server's address and a pairing code: only then click "Add a device" on the server, so the code (valid 10 minutes)
cannot run out while it works. A wrong or expired code is asked for again. It pairs, saves the server's certificate
fingerprint (a changed certificate is refused: someone may be in between) and shows it: check it matches the one
on the server's Settings page. For scripted installs: `bash -s -- --client https://SERVER:8094 --code CODE --yes`.

It then installs:

- the VÖR skill in remote mode;
- Claude Code itself, with Anthropic's official installer, if it is missing (you log in on its first run);
- the MCP tool (`ask_vor` and `vor_status`), registered with `claude mcp add --scope user vor`;
- `vor-claude`, which connects to the remote server instead of starting a local one.

All of these use a small local link service listening only on `http://127.0.0.1:18094` (`--link-port` to change) that
forwards to the server over HTTPS with this computer's key. The link runs as a systemd user service (`vor-link`);
without systemd run `python3 .../integrations/link/vor_link.py serve`.

Settings are saved to `~/.config/vor/local.json` (mode 600). Options: `--link-port PORT`, `--no-mcp`,
`--no-launcher`, `--yes`.

#### Apps such as Hermes or OpenClaw

Through the local link: base URL `http://127.0.0.1:18094/v1`, any non-empty key. Or directly to the server: base URL
`https://SERVER:8094/v1` with an app key (Settings → Devices and apps → "Add an app") if the app accepts the server's
certificate. Known Hermes behaviour: with other provider keys present it may fall back to them; remove them for
local-only use.

#### Security

- Keys are stored only as SHA-256 hashes.
- Each device or app can be removed individually at any time (cuts that one off at once).
- Device and app keys reach the model only; Settings and device management stay on the server's own computer or
  require a hand-set server API key.
- 10 wrong keys within 10 minutes block that address for 15 minutes (HTTP 429); 5 wrong pairing codes cancel the
  current code.
- Plain HTTP is accepted only from the server's own computer; from the network a plain request gets "use https://".
- No firewall changes are made by VÖR; open the port only if a client cannot connect.

### Manual install (build from source)

#### 1. Prerequisites

- An NVIDIA driver of the R580 branch or newer. In WSL2, install the driver on **Windows** only; never install a Linux
  GPU driver inside WSL.
- GCC 13 or newer, CMake 3.24 or newer, Ninja, Python 3.12 or newer with venv, and git. On Ubuntu 24.04:
  `sudo apt install build-essential cmake ninja-build python3-venv git`. CUDA comes from NVIDIA's Python packages
  (next step); no system CUDA install is needed.

#### 2. Build

```sh
git clone https://github.com/Daanish-Alif/vor && cd vor
CUDA=$(tools/cuda_toolchain.sh .cuda)                                   # NVIDIA's CUDA 13.5 packages, pinned
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DVOR_MODELS=qwen4exp -DCMAKE_CUDA_ARCHITECTURES=89 \
    -DCUDAToolkit_ROOT=$CUDA -DCMAKE_CUDA_COMPILER=$CUDA/bin/nvcc
cmake --build build -j
export LD_LIBRARY_PATH=$PWD/.cuda/cuda/lib64
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt     # the server's Python packages
bin/vor --version                                                       # v0.1.0-alpha.3
```

#### 3. Download and convert the model

The source is Unsloth's `Qwen4-35B-A3B-GGUF`, quantization `UD-Q8_K_XL`, at a pinned revision:

```sh
.venv/bin/pip install huggingface_hub
.venv/bin/hf download unsloth/Qwen4-35B-A3B-GGUF --revision 85a51187d937d87d799be9a10fa30732ee31432c \
    --include "UD-Q8_K_XL/*" --local-dir models/src
sha256sum models/src/UD-Q8_K_XL/*.gguf
#   fd55f4db710a8b485d1cbc9fdf251e3e66291c23b97c7215cd97f327687fa9c7  ...-00001-of-00002.gguf
#   537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e  ...-00002-of-00002.gguf

G=models/src/UD-Q8_K_XL/Qwen4-35B-A3B-UD-Q8_K_XL-00001-of-00002.gguf
.venv/bin/python tools/convert/convert.py --gguf $G --no-vision --exact --name "Qwen4-35B-A3B UD-Q8_K_XL exact" \
    --out models/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor
.venv/bin/python tools/convert/convert.py --gguf $G --no-vision --verify models/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor
sha256sum models/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor
#   f2e36e129a2747e6f1e593119b80962f781b3c3b9be31969172ef4690083e0c9
```

The conversion needs about 22 GB of RAM and a few minutes. `--verify` must end with `0 differ`. After that the GGUF
files can be deleted.

#### 4. Run

```sh
bin/vor serve --config my.json      # my.json: see below
```

```json
{"version": 2,
 "models": [{"model": "models/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor", "vision": "off"}],
 "engine": {"profile": "c14.1-ctx256k-res32k-vram16gb-ram32gb", "spec": 0},
 "server": {"host": "127.0.0.1", "port": 8094}}
```

For Claude Code, `integrations/claude-code/install.sh --model models/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor` installs the
VÖR skill (`~/.claude/skills/vor`), the VÖR Skill CLI (`vor-skill`) and the experimental VÖR Claude Launcher
(`vor-claude`).

### WSL2 notes

- WSL2 gives Linux only half of the Windows RAM by default. Set the amount in `%UserProfile%\.wslconfig` and run
  `wsl --shutdown` afterwards, for example on a 64 GB machine:
  ```ini
  [wsl2]
  memory=56GB
  swap=0
  ```
- Keep the model file inside the Linux file system (for example `~/vor/models`), not under `/mnt/c`: reads through
  `/mnt/c` are many times slower.
- The tuned profiles are for 16 GB of VRAM and 32 GB of RAM (C17: 8 GB and 64 GB); other machines get
  `c14.1-ctx256k-res32k-auto-vram<N>gb-ram<N>gb` (see Profiles).
  Tuned profiles for 8 GB GPUs are in development.

## APIs

VÖR serves OpenAI-compatible (`/v1/chat/completions`, `/v1/completions`, `/v1/responses`) and Anthropic-compatible
(`/v1/messages`) endpoints on `127.0.0.1` by default. On any other address, set an API key with `--api-key`; the server warns when none is set.

## License

MIT; see `LICENSE`. Third-party notices are in `THIRD_PARTY_LICENSES`.
