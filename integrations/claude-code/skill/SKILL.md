---
name: vor
description: Ask the local VÖR model (Qwen4-35B-A3B with exact weights on the VÖR Engine) a question, fully offline. Use when the user asks to use the local model, VÖR, local LLM or Qwen locally, wants a second opinion from a local model, or wants code or text processed without sending it to an external service. The server starts on demand and stops itself after 15 minutes idle.
---

# VÖR local inference

One command does everything: it starts the server if needed, sends the request and prints the answer.

```bash
S=~/.claude/skills/vor/scripts/vor_local.py
$S ask "Explain what this regex does: ^c[^\s-]{8,}$"
$S ask -f path/to/a.py -f path/to/b.py "Find the bug in the month arithmetic."   # files are inlined
git diff | $S ask -                                                              # prompt from stdin
$S ask --max-new 1024 --system "Answer in one paragraph." "..."
$S status      # running?, profile, idle seconds
$S stop        # stop now (frees the GPU and RAM)
$S check       # the install: engine, model file, profiles (starts nothing)
```

Progress and timings go to stderr; only the model's answer goes to stdout.

## Profiles

- `c14` (default): general GPU ranking, coding RAM-versus-SSD ranking. 256K context, FP16 KV, exact weights, greedy.
- `c4.1` (`--profile c4.1`): the conservative choice, general ranking everywhere; scored highest on the exact-260K gate.
- `c6` (experimental, `--profile c6`): coding ranking for GPU, RAM and SSD.

Use c6 only when the user asks for it. Switching to or from one needs `--switch`; a switch never
interrupts a running request. On experimental profiles the edit-header normalizer is off unless `--normalize` is given.

If the user started VÖR themselves (`vor serve`), the skill uses that server when its profile is the one asked for. With
another profile it exits with status 3 and says which one runs: tell the user, and pass `--switch` only if they agree to
stop their server.

With `-f` files, a bare path line written directly before an edit block is labelled `FILE: <path>` when it is exactly
one of the `-f` paths (deterministic; never guesses a path, never changes code). `--raw` prints the model's text unchanged.

## Prompting it well

- Put rules, output formats and constraints in the prompt (it is placed after any `-f` files), not only in `--system`:
  at long context, rules stated before tens of thousands of tokens of code can be dropped.
- For tool use, expect its native `<tool_call><function=...>` format at long context rather than a custom JSON one.
- Strong: retrieval anywhere in 256K, debugging from a bug report, ignoring stale docs or decoy code. Weak: exact hand
  arithmetic and long-context edits between look-alike sibling classes: check its edits.

## Notes

- Everything stays on this machine (127.0.0.1). Do not send its output to external services unless asked.
- One engine at a time: the server holds the run lock, so it will not start while another GPU job runs.
- Large prompts are refused, never truncated. Cold start is about 15-30 s plus prompt reading (about 2,000 tokens/s).
- The answer is from a 35B-A3B local model: verify code it writes (run tests) before relying on it.
- Settings: `~/.config/vor/local.json`. Logs and state: `~/.local/state/vor/`.
