# Contributing to VÖR

VÖR is in alpha. Rules that apply now:

- **Fidelity first.** A change that alters numerics needs a KL measurement against the reference and a functional
  quality check. Speed alone never qualifies a change.
- **Profiles are protected.** Every engine change must keep the token fingerprints of every shipped profile
  (`c4.1`, `c6`, `c14`) identical on the reference machine. New engine features are off by default, and only a
  profile turns them on.
- **No silent degradation.** The engine never lowers precision, context or KV quality on its own to make a model fit.
- **Platform code stays in the platform layer** (`src/platform`), with a Linux and a Windows body.
- **Evidence with every performance claim:** revisions, command, configuration, hardware and raw output.

## License

By contributing you agree that your contribution is licensed under the MIT License (`LICENSE`). Third-party notices
are in `THIRD_PARTY_LICENSES`.
