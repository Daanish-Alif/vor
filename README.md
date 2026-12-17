<p align="center"><a href="https://daanish.dev/vor/"><img src="docs/assets/readme-banner.png" alt="VÖR: computation optimized for maximum fidelity" width="100%"></a></p>

<p align="center">
  <a href="https://github.com/Daanish-Alif/vor/releases"><img src="https://img.shields.io/github/v/release/Daanish-Alif/vor?include_prereleases&style=flat-square&color=4D88FF&labelColor=111B2B" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-4D88FF?style=flat-square&labelColor=111B2B" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platform-Linux%20%7C%20WSL2-4D88FF?style=flat-square&labelColor=111B2B" alt="Platform: Linux | WSL2">
  <img src="https://img.shields.io/badge/GPU-NVIDIA%20RTX%2040%20%C2%B7%208%20GB%2B-4D88FF?style=flat-square&labelColor=111B2B" alt="GPU: NVIDIA RTX 40 · 8 GB+">
</p>

<p align="center">
  <a href="https://daanish.dev/vor/"><b>Website</b></a> ·
  <a href="#install"><b>Install</b></a> ·
  <a href="docs/"><b>Docs</b></a> ·
  <a href="CHANGELOG.md"><b>Changelog</b></a> ·
  <a href="https://github.com/Daanish-Alif/vor/releases"><b>Releases</b></a>
</p>

VÖR runs large mixture-of-experts LLMs on your own NVIDIA GPU, with contexts up to 1M tokens, without trading intelligence to make them fit: the weights you choose are the weights that run; experts are placed across GPU VRAM, system RAM and NVMe SSD.

> [!NOTE]
> v0.1.0-alpha.3 is an alpha. Linux x86-64 with an NVIDIA RTX 40 series (Ada, sm_89) GPU is the tested target; Linux in WSL2 works and is being validated; native Windows is planned.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/Daanish-Alif/vor/main/install.sh | bash
```

The installer checks the machine, then asks a few questions one at a time (install folder, prebuilt engine or build from source, model, launch profile, Claude Code skill), shows a summary, and only then installs. Everything goes into one folder (default `~/.local/share/vor`) plus the `vor` command in `~/.local/bin`. Run it again to upgrade or to resume an interrupted download.

| Choice | What it does |
|---|---|
| **Inference engine + client** | Runs the model on this machine. Installs the engine, downloads and converts the model, sets up the Console, Claude Code skill, MCP tools and launcher. |
| **Client only** | Uses a VÖR server on your network. Pairs with a code, installs Claude Code if missing, and sets up the VÖR link. |

Full guide, manual build, client setup and WSL2 notes: [docs/install.md](docs/install.md).

## Why VÖR

Small models are the usual fix; VÖR keeps the chosen fidelity and puts the engineering into placement.

<table>
<tr>
<td>

**01 · The weights you choose are the weights that run.**

Exact published weights, byte-identical tensors, nothing re-quantized.

</td>
<td>

**02 · Placement, not reduction.**

Busiest experts in VRAM, next in RAM, the long tail on NVMe.

</td>
</tr>
<tr>
<td>

**03 · Nothing is lowered behind your back.**

Precision and context are never reduced silently to fit.

</td>
<td>

**04 · Long conversations that stay warm.**

A conversation cache in RAM and on disk brings a returning conversation back in about a second, even after a restart.

</td>
</tr>
</table>

## Performance

| | |
|---|---|
| Generation | ~75 tokens/s |
| Prompt processing | 3,200+ tokens/s (55,000-token prompt) |
| Context | up to 1M tokens (256K in the released profiles) |
| Model | Qwen4-35B-A3B, 8-bit, exact weights |

<sub>Measured with v0.1.0-alpha.2 on Test bench A (16 GB RTX 40 series GPU, 32 GB RAM). 8 GB laptop GPUs run it too, with the C17 profile.</sub>

## Use it

```sh
vor serve --config ~/.local/share/vor/config.json
vor update --check
vor update
vor profiles
vor profiles use NAME
```

Apps talk to VÖR through OpenAI- and Anthropic-compatible APIs (see [APIs](#apis)). The Console is a web dashboard with live status, chat, and a Settings page for profile, context length, defaults, API key, and network access. Claude Code gets a skill, MCP tools (`ask_vor`, `vor_status`), and the experimental `vor-claude` launcher. Other devices on your network pair over HTTPS with a one-time code.

## Profiles

A profile is a complete, versioned launch recipe: engine settings plus the expert rank lists.

| Profile | GPU expert ranking | RAM/SSD ranking | Status | Notes |
|---|---|---|---|---|
| `c14.1` | general | coding | **default** | fastest; decoding matches `c4.2` on the reference fingerprint |
| `c4.2` | general | general | stable | the conservative choice; highest score on the exact-260K context test |
| `c6.1` | coding | coding | experimental | |
| `c17` | general | coding | stable | for 8 GB GPUs: C14.1's ranking, 24K tokens of the conversation in VRAM |

Each profile names the hardware it was tuned for, for example `c14.1-ctx256k-res32k-vram16gb-ram32gb` (16 GB of VRAM, 32 GB of RAM). The installer gives a machine with that GPU and RAM its tuned profile. Any other machine gets an auto-fitted C14.1 named after its own VRAM and RAM, for example `c14.1-ctx256k-res32k-auto-vram8gb-ram62gb`: C14.1's ranking and exact math, not tuned for that machine, with the memory budget the engine plans at each start from the memory free then.

## Ecosystem

| Available now | In development |
|---|---|
| Engine | Cloud launcher |
| Console | Hugging Face .vor model files |
| Claude Code skill | More models |
| MCP tools | |
| Claude launcher (experimental) | |
| Standard APIs and pairing | |

## Roadmap

| Version | Focus |
|---|---|
| v0.1 | Engine (now in alpha) |
| v0.2 | Desktop app |
| v0.3 | Breadth |
| v0.4 | Fidelity lab |
| v1.0 | Stable |

## Documentation

- [docs/install.md](docs/install.md) — full install guide, manual build, client setup, WSL2 notes
- [docs/running.md](docs/running.md) — running the server, updating, profiles
- [docs/building.md](docs/building.md) — building from source
- [docs/model-file.md](docs/model-file.md) — model file format and conversion
- [docs/probe.md](docs/probe.md) — hardware probe
- [CHANGELOG.md](CHANGELOG.md) — what changed in each release

## APIs

VÖR serves OpenAI-compatible (`/v1/chat/completions`, `/v1/completions`, `/v1/responses`) and Anthropic-compatible (`/v1/messages`) endpoints on `127.0.0.1` by default. Network access is switched on in the Console's Settings; the server then uses HTTPS with its own certificate, and every request from another computer needs a key: a paired device's (pair with a one-time code) or an app key. Programs on the server itself need none.

## License

MIT; see `LICENSE`. Third-party notices are in `THIRD_PARTY_LICENSES`.

<p align="center"><sub>Built by <a href="https://daanish.dev">Daanish Alif</a> · <a href="https://daanish.dev/vor/">daanish.dev/vor</a></sub></p>
