# Example configurations

> **Scope:** VÖR v0.1.0-alpha.2 supports **Qwen4-35B-A3B** only. Other models named on this page come from the upstream engine's code, are not built into VÖR releases, and are not supported until they are tested.

Start with `bin/vor serve --config vor_config.json`. Model paths are relative to the file. Settings: [configuration](index.md).

## One GPU (32 GB) and RAM

```json
{
  "version": 2,
  "models": [{ "model": "model.vor", "gpu": "0", "max-context": 262144, "kv": "int8" }],
  "engine": { "resident-experts": true, "vram-reserve-mib": 700 },
  "server": { "host": "127.0.0.1", "port": 8080 }
}
```

## A GPU and a smaller second card (peer expert tier)

Like the first, with `"gpu": "0,1"`, `"gpu-mode": "peer"` and `"vision": 1`, which runs the image encoder on the second card too.

## Inkling 2 Mini on one card

The whole model sits on the card; the context takes what the weights leave (guide).

```json
{
  "version": 2,
  "models": [{ "model": "Inkling-2-Mini-NVFP4-MX8.vor", "gpu": "0", "max-context": 262144, "vision": "dynamic" }],
  "server": { "host": "127.0.0.1", "port": 8080 }
}
```

## A low-VRAM card

Like the first, with `"max-context": 65536`, `"kv": "q4_0"` and `"vram-reserve-mib": 1024`.

Several models: [models and the router](models.md). `"relaxed-drafting": 0.5` in an entry trades exactness under sampling for speed
(precision).
