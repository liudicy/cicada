# Contributing to Cicada

Cicada is open-source, with an **Issue-First / Invite-Only** pull-request policy.

## Before writing code

- **Unsolicited pull requests are automatically closed** (including new features, UI changes, AI providers, and full-interface translations).
- **Bug reports and feature requests**: [open an Issue](https://github.com/wquguru/cicada/issues/new) with reproduction steps, platform/OS version, and logs if applicable. Clear bug reports and root-cause analyses are always welcome.
- **When PRs are accepted**: once a maintainer triages an issue and adds the `pr-welcome` or `help wanted` label, you are welcome to submit a narrowly scoped PR that references `#<issue-number>`.

## Rules for invited PRs

Read [AGENTS.md](AGENTS.md) before making changes:

1. **One change per PR**, branched cleanly off `main` (never stacked on unrelated branches).
2. **Mac is the reference**: UI surfaces, prompts, localization keys, and the meeting record format land on Mac first; ports follow byte for byte.
3. **Privacy boundary**: never change where audio or text leaves the device without explicit design approval on the issue.
4. **Zero third-party dependencies, zero binaries, zero version bumps**: do not commit compiled files or images, do not touch `VERSION`, and run `python3 scripts/lint.py` (no inline code comments) and `scripts/test.sh` before submitting.
