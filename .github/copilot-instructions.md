# Instructions for GitHub Copilot in this repository

This repository is `spk-compile` plus CI. CI runs `spk-compile.py`; when a build
fails and the failure is not a plain missing dependency, it opens an issue
(label `ci-failure`) and assigns it to you.

1. Fix the root cause in `spk-compile.py` or its patches. Do not skip, disable or
   weaken a build step, a test, a checksum or a signature to make a build pass.
2. Open a pull request. Never push to `main`; a human reads and merges every
   change (`NO_VIBE_CODING.md`).
3. Say in the PR what you built, what you only configured, and what you booted.
   Do not claim more than was checked.
4. Upstream source versions and their checksums change only with a stated reason.
   Do not rewrite vendored or upstream code.
5. Keep the SmechOS rules: classic `sudo` and GNU coreutils (no sudo-rs, no
   uutils), IWD for Wi-Fi (never wpa_supplicant), US English spelling.
6. Disclose AI help in the commit message, as `NO_VIBE_CODING.md` requires.
7. The block between `CI-AUTO-DEPS-*` markers in `spk-compile.py` is written by
   `scripts/auto_deps.py`; fix the script rather than hand-editing the block.
