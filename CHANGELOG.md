# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Changed

- C17 (both variants) is now stable. Its 256K KL check is settled: with C17's settings on Test bench A the KL against the full-VRAM FP16 reference is 0.000655 (C14.1: 0.000584; noise floor 0.000464). The 0.0024 measured on Test bench B comes from the 8 GB GPU, where most experts run on the CPU and its kernels round activations to 8 bits: any profile on an 8 GB GPU shows it, with perplexity not worse.
- Network access can be switched on before any device or key exists. A request from another computer always needs a key (a paired device's or an app's); without one it sees only "key required", and pairing stays open. This fixes the first-time setup, where a device could not pair because network access needed a paired device first.
- The client install says when `~/.local/bin` is not on the shell's PATH yet, and how to fix it (log out and in, or `source ~/.profile`).

## [v0.1.0-alpha.3] - 2026-12-15

### Added

- Conversation cache enabled in every profile (1 GiB RAM + 16 GiB disk for 16 GB
  GPU profiles, 8 GiB RAM + 32 GiB disk for C17).
  A returning conversation resumes from cache: first token in ~1 s instead of
  15.6 s (Test bench A, 63K-token prompt) or 0.4–8 s instead of 72–116 s (Test bench B).
  Decode speed is unchanged.
  Note: a resumed conversation recomputes its last few tokens, so output may
  differ slightly from a fresh read (same model, same exact weights).
- New C17 profile (experimental, `c17-ctx256k-res24k-vram8gb-ram64gb`) for 8 GB GPUs, replacing the untuned
  starter `c4.1-vram8gb-ram64gb`:
  C14.1's expert ranking with 24K tokens of conversation in VRAM instead of
  32K, leaving room for more experts on the GPU.
  Prompt reading 885 vs 557 tokens/s on Test bench B (+59%); decode unchanged (~30 tokens/s).
  No gain on 16 GB GPUs. KL vs the full-VRAM FP16 reference: 64K within noise (0.0024 vs 0.0026); 256K 0.0024, above
  the 0.0005 noise floor with perplexity not worse; under investigation.
- C17 for 48 GB of RAM (`c17-ctx256k-res24k-vram8gb-ram48gb`): the same settings; at the full 256K context VÖR
  needs about 41 GiB, so every expert stays in VRAM or RAM. Verified on Test bench B limited to 44 GiB: identical
  tokens, prompt reading 475 vs 494 tokens/s, decode 25.2 vs 25.3 tokens/s, nothing read from the SSD.
- Settings page: new "RAM budget" field (GiB, 4–1024, empty = profile default).
  Written as `resident-budget-gib` after the profile so it takes precedence.
- Added a client-only install path (`install.sh --client https://SERVER:8094 --code CODE`) that sets up the VÖR skill, MCP tool,
  and `vor-claude` against a remote VÖR server without requiring a local GPU or model download.
- Added the `ask_vor` and `vor_status` MCP tools, registered with `claude mcp add --scope user vor`, so Claude Code
  can call a remote VÖR server as a tool while staying on the user's Anthropic model.
- Added `vor-claude` remote-server support: connects to a network VÖR server with the stored API key instead of
  starting a local server.
- LAN security: with network access on, the server speaks HTTPS with its own certificate (fingerprint on the
  Settings page). Settings → Devices and apps pairs a computer with a one-time code or adds a key for an app (Hermes,
  OpenClaw); every device and app has its own key (stored hashed), removable at once; device and app keys reach the
  model only. Lockout after 10 wrong keys (15 minutes); without a key the network sees only "key required".
- VÖR link (`integrations/link/vor_link.py`): on a client, pairs with the server, pins its certificate and serves
  `http://127.0.0.1:18094` for the skill, the MCP tool, vor-claude and any app; runs as the `vor-link` user service.
- The client install pairs instead of asking for an API key: `install.sh --client https://SERVER:8094 --code CODE`.
- `vor update` and `vor update --check`: look for a newer release on GitHub, show its notes, and install it with its
  own installer, keeping the model, settings and paired devices; restarts the server or the link if they ran. Manual
  only: VÖR never checks by itself. On a client, `vor status` shows the link and the server.

### Changed

- Profile names now say what they contain: `<profile>-ctx<context>-res<resident>-vram<N>gb-ram<N>gb`, for example
  `c14.1-ctx256k-res32k-vram16gb-ram32gb`: C14.1, 256K-token context, 32K tokens of the conversation resident in
  VRAM, tuned for 16 GB of VRAM and 32 GB of RAM.
- Profiles renamed because their settings changed:
  - `c14` → `c14.1` (default)
  - `c4.1` → `c4.2` (stable)
  - `c6` → `c6.1` (experimental)
  Each is the old profile plus conversation cache; GPU and RAM expert placement
  unchanged.
- C14.1 raises the RAM budget (`resident-budget-gib`) from 23 to 25 GiB:
  ~10% faster decoding on Test bench A (54.1 → 59.5 tokens/s, nothing else
  running). Lower it in Settings if you run a desktop or other programs.
- Auto-fitted profile renamed `c14-this-machine` → `c14.1-ctx256k-res32k-auto-vram<N>gb-ram<N>gb`, named after the
  machine's own VRAM and RAM (issue #30), built from C14.1.

### Upgrading

- `vor update` arrives with this release: update to it once with the one-command install; later updates can use
  `vor update`.
- A server with network access on now speaks HTTPS on its port automatically (no setting; it starts on the first run
  after the update). Clients that used `http://SERVER:8094` must switch to `https://`; the easiest way is to pair
  them again with `install.sh` ("Client only"). A hand-set API key keeps working over HTTPS. A server that answers
  only its own computer (the default) is unchanged.
- `install.sh` maps the old profile names in `config.json` to the new ones
  automatically.
