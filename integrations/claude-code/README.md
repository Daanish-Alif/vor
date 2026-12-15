# VÖR for Claude Code

| Part | What it is |
|---|---|
| VÖR skill (`skill/`, installed as `~/.claude/skills/vor`) | Claude Code asks the local model: `vor_local.py ask ...`. Starts the server on demand, stops it after 15 idle minutes. |
| VÖR Skill CLI (`bin/vor-skill`) | `profiles`, `check`, `start [PROFILE]`, `status`, `stop` for that server. |
| VÖR Claude Launcher (`bin/vor-claude`, **experimental**) | Runs Claude Code with the local model as its backend, in an isolated config with no cloud credentials. Not an Anthropic-supported configuration. |

Install, after building VÖR and converting the model:

```sh
integrations/claude-code/install.sh --model /path/to/Qwen4-35B-A3B-UD-Q8_K_XL-exact.vor
```

Options:
- `--profile`: the default profile (`c14.1-ctx256k-res32k-vram16gb-ram32gb`).
- `--port`: the server port (`8094`).
- `--memory-max`: the server's memory cap (`27G`), applied through a systemd user scope where one exists.
- `--lock PATH`: a run lock shared with other GPU jobs.
- `--ld-library-path DIR`: where CUDA's libraries are, when they aren't installed system-wide.

The installer only writes to `~/.claude/skills/vor`, `~/.local/bin` and `~/.config/vor/local.json`.

The server only listens on `127.0.0.1`. One engine runs at a time.
