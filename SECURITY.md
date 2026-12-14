# Security policy

## Reporting a vulnerability

Please report security problems privately: open the repository's **Security** tab and choose **Report a
vulnerability**. Do not open a public issue for them.

Include what you found, how to reproduce it, the VÖR version (`vor --version`) and your platform. You will get an
answer as soon as possible. A fix is released before the details are made public.

## Scope

- The `vor` engine and server, the converter in `tools/convert`, the installer and the Claude Code integration in
  `integrations/`.
- The server binds `127.0.0.1` by default. On any other address it warns when no API key is set; always set one
  (`--api-key`) before exposing it to a network. Exposing it without a key is outside the supported configuration.
- Model weights, the NVIDIA driver and CUDA libraries, and third-party Python packages are not part of VÖR; report
  their problems to their publishers.

## Supported versions

VÖR is in alpha: only the latest release receives fixes.
